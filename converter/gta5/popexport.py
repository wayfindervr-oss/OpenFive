"""Runtime data for ambient peds and traffic (``converter/population.py export``).

Output (derived from the player's files, gitignored), ``gamedata/population/``:

* ``areas/<area>.json``: everything the runtime needs around one place
  (default radius 420 m):

  - ``roads``: the story-mode vehicle nodes (YND, update.rpf copies) and
    their directed links (lanes forward / backward, lane offset, narrow,
    length), node speed class, special type, density, junction flag;
  - ``lights``: traffic-light junctions: the junction node, its stop nodes
    (special 15) grouped into two phases by approach axis, the crossings at
    it, and the traffic light props (``prop_traffic_*`` placed in the active
    map) within 30 m;
  - ``walk``: the ped network: navmesh footpath polygons (YNV flags0 & 4;
    not underground / water / interior) as nodes at their centroids, joined
    across shared edges (also across navmesh cells), plus the YND ped
    crossing nodes (special 10 / 18) joined to the nearest footpath polygon
    and to each other across the road (``crossings``);
  - ``scenarios``: scenario points of the types we have clips for: region
    points (``scenario/*.ymt``) and archetype spawn points
    (``CExtensionDefSpawnPoint`` on placed props), with hours, probability,
    model set;
  - ``zones``: popzone boxes over the area with their story-mode schedule.

* ``population.json``: schedules (12 two-hour slots: max peds / scenario
  peds / cars / parked, ped and car groups with percentages) of the zones in
  the areas, the groups' models, which models were exported (and their
  outfits), the scenario types -> clips, the movement clips per model.
* ``peds/<model>/<k>/``: ``<model>.glb`` + ``ped.json`` + ``tex/`` per random
  outfit (one drawable and texture per component, as the game varies ambient
  peds), the same format as ``gamedata/chars`` (charexport).
* ``anims/<dictionary>/<clip>.tres``: movement (idle / walk / run), the
  scenario base clips and the shove reactions (``reaction@shove``).
* Vehicles of the zones' car groups go to ``gamedata/vehicles`` through the
  vehicle exporter (``vehexport.export_models``).
"""

from __future__ import annotations

import json
import math
import random
import re
import time
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

from . import population as pop
from .assets import ArchiveCache, AssetIndex
from .hashes import joaat
from .meta import Meta, Pso, is_pso
from .paths import REPO_ROOT, cache_dir
from .ynd import parse_ynd_file, area_of
from .ynv import F0_FOOTPATH, F0_UNDERGROUND, F0_WATER, F1_INTERIOR, F1_ROAD, CELL_SIZE, GRID_ORIGIN, parse_ynv

AREAS = {"legion": (195.0, -934.0), "grove": (100.0, -1940.0),
         # the audio capture rows' places (round 11): their traffic and peds are part of what the game hears
         "vespucci": (-1250.0, -1500.0), "sandy": (1960.0, 3740.0), "airport": (-1700.0, -2834.0)}
# areas whose ped / vehicle models are picked from their own schedule (the AUTO_PEDS / AUTO_CARS
# heaviest models of the 14:00 and 23:00 slots' groups); legion and grove keep their hand-picked lists
AUTO_PEDS = 8
AUTO_CARS = 6
RADIUS = 420.0
OUT = REPO_ROOT / "gamedata" / "population"

# ped models exported per area (from the areas' 14:00 / 23:00 schedules' groups)
PED_MODELS = {
    "legion": ["a_m_y_business_01", "a_f_y_business_01", "a_m_m_business_01", "a_f_y_business_02",
               "a_f_m_bevhills_01", "a_m_y_genstreet_01", "a_f_y_tourist_01", "a_m_m_tramp_01",
               "a_m_y_bevhills_01", "a_f_m_ktown_01",
               # scenario model sets at the reference poses (ANIMAL_DOG_RETRIEVER on the plaza)
               "a_c_retriever", "a_c_husky",
               # the rest of BUM: the 22-02 hang-out cluster of four by the plaza
               "a_m_o_tramp_01", "a_f_m_tramp_01"],
    "grove": ["a_m_y_soucent_02", "a_f_y_soucent_01", "a_m_m_soucent_01", "a_f_m_fatbla_01",
              "g_m_y_ballaeast_01", "g_m_y_ballaorig_01", "a_m_y_downtown_01", "a_f_m_skidrow_01",
              # the rest of GANG_BALLAS / GANG_BALLAS_FEMALE and ANIMAL_DOG_ROTTWEILER: the
              # cul-de-sac's hang-out / smoking / dog scenario points
              "g_m_y_ballasout_01", "g_f_y_ballas_01", "a_c_rottweiler",
              # ANIMAL_DOG_SHEPHERD (the cul-de-sac's WORLD_DOG_SITTING_SHEPHERD points)
              "a_c_shepherd"],
}
OUTFITS = 2
VEHICLE_MODELS = ["asea", "premier", "stanier", "washington", "taxi", "intruder", "emperor", "baller", "bus", "faggio2", "bagger",
                  "buffalo", "infernus",
                  # VEH_LARGE_CITY (10 % of the Pillbox slots): the box truck the Legion landmark references
                  # show behind the plaza, day and night
                  "mule"]
SCENARIO_TYPES_MAX = 24
# atlas cell size (px) of the one-draw far ped LODs (ped_atlas_gltf): med from 25 m, low from 50 m
ATLAS_CELL = {"med": 256, "low": 128}
SHOVE_DICT = "reaction@shove"
SHOVE_CLIPS = ("shoved_back", "shoved_front", "shoved_left", "shoved_right")
LOCO = ("idle", "walk", "run")
DRIVER_DICT, DRIVER_CLIP = "veh@std@ds@base", "sit"  # the standard car driver's seated idle
PATHS_RPF_UPDATE = "update/update.rpf/x64/levels/gta5/paths.rpf"


# ---------------------------------------------------------------------------
# shared data


class PopData:
    """Every population file the export needs (story-mode copies)."""

    def __init__(self, ac: ArchiveCache, listing: dict) -> None:
        self.ac = ac
        self.listing = listing
        rd = lambda a, e: ac.read((a, e))  # noqa: E731
        self.zones = pop.parse_popzone_ipl(rd("update/update.rpf", "common/data/levels/gta5/popzone.ipl").decode("utf-8", "replace"))
        self.zonebind = pop.parse_zonebind(Pso(rd("update/update.rpf", "x64/levels/gta5/zonebind.ymt")))
        self.schedules = pop.parse_popcycle(rd("update/update.rpf", "common/data/levels/gta5/popcycle.dat").decode("utf-8", "replace"))
        self.groups = pop.parse_popgroups(Pso(rd("update/update.rpf", "x64/levels/gta5/popgroups.ymt")))
        self.peds = pop.parse_peds_pso(Pso(rd("update/update.rpf", "x64/data/peds.ymt")))
        self.clipsets = pop.parse_clip_sets(Pso(rd("update/update.rpf", "x64/data/anim/clip_sets/clip_sets.ymt")))
        self.scenarios = pop.parse_scenarios_meta(rd("common.rpf", "data/ai/scenarios.meta").decode("utf-8", "replace"))
        self.ped_sets = pop.parse_model_sets(rd("update/update.rpf", "common/data/ai/ambientpedmodelsets.meta").decode("utf-8", "replace"))
        self.names: dict[int, str] = {}
        for n in list(self.schedules) + list(self.scenarios) + list(self.ped_sets):
            self.names[joaat(n)] = n
        for s in self.schedules.values():
            for sl in s.weekday:
                for n, _ in sl.peds + sl.cars:
                    self.names[joaat(n)] = n
        for n in self.peds:
            self.names[joaat(n)] = n
        # clip dictionaries (YCD file names; the copy latest in the override order wins)
        from chars_listing import load_listing as chars_listing  # type: ignore

        from .peds import dlc_rank
        self.dlc = [x.lower() for x in re.findall(r"dlcpacks:/([^/<]+)/", rd("update/update.rpf", "common/data/dlclist.xml").decode("utf-8", "replace"), re.I)]
        self.ycd: dict[int, tuple[int, tuple[str, str], str]] = {}
        for a, e, _v, _s in chars_listing()["ycd"]:
            name = e.lower().rsplit("/", 1)[-1][:-4]
            r = dlc_rank(a, self.dlc)
            h = joaat(name)
            if h not in self.ycd or r > self.ycd[h][0]:
                self.ycd[h] = (r, (a, e), name)
        self.scenario_vehicle_types = {joaat(n) for n, s in self.scenarios.items() if "Vehicle" in s.kind}

    def name(self, h: int) -> str:
        return self.names.get(h, f"0x{h:08X}")

    def schedule_for(self, x: float, y: float) -> tuple[pop.ZoneBox | None, str | None]:
        z = pop.zone_at(self.zones, x, y)
        if z is None:
            return None, None
        zb = self.zonebind.get(z.id.lower())
        return z, (self.name(zb.sp_schedule) if zb else None)

    def clip_of_set(self, clipset_name: str) -> tuple[str, int] | None:
        """(dictionary name, first clip hash) of a clip set."""
        cs = self.clipsets.get(joaat(clipset_name))
        if cs is None:
            return None
        d = self.ycd.get(cs.dictionary)
        if d is None:
            return None
        return d[2], (cs.clips[0] if cs.clips else 0)


# ---------------------------------------------------------------------------
# roads and traffic lights


def _load_ynds(ac: ArchiveCache, listing: dict, cx: float, cy: float, r: float):
    have = {(a.lower(), e.lower()): (a, e) for a, e, _v, _s in listing["paths"] if e.endswith(".ynd")}
    nodes = {}
    areas = set()
    step = 256.0
    for dx in np.arange(-r, r + step, step):
        for dy in np.arange(-r, r + step, step):
            areas.add(area_of(cx + float(dx), cy + float(dy)))
    for area in sorted(areas):
        loc = have.get((PATHS_RPF_UPDATE, f"nodes{area}.ynd")) or have.get(("x64e.rpf/levels/gta5/paths.rpf", f"nodes{area}.ynd"))
        if loc is None:
            continue
        for n in parse_ynd_file(ac.read(loc)).nodes:
            nodes[(n.area, n.id)] = n
    return nodes


def roads_for(ac, listing, cx, cy, radius, allnodes: dict | None = None):
    """``allnodes``: every node already loaded (export_tiles: the whole map once)."""
    if allnodes is None:
        allnodes = _load_ynds(ac, listing, cx, cy, radius + 300)
    keep = {k for k, n in allnodes.items() if math.hypot(n.pos[0] - cx, n.pos[1] - cy) <= radius}
    # link targets just outside stay in so lanes do not end at the edge
    for k in list(keep):
        for la, ln, _ in allnodes[k].links:
            if (la, ln) in allnodes:
                keep.add((la, ln))
    order = sorted(keep)
    idx = {k: i for i, k in enumerate(order)}
    nodes = []
    for k in order:
        n = allnodes[k]
        nodes.append([round(n.pos[0], 2), round(n.pos[1], 2), round(n.pos[2], 2), n.speed, n.special,
                      int(n.is_junction) | int(n.switched_off) << 1 | int(n.highway) << 2 | int(n.tunnel) << 3
                      | int(n.offroad) << 4 | int(n.vehicle) << 5, n.density, n.street])
    links = []
    for k in order:
        n = allnodes[k]
        for li in n.link_info:
            t = (li.area, li.node)
            if t not in idx:
                continue
            links.append([idx[k], idx[t], li.lanes_forward, li.lanes_backward, round(li.lane_offset, 3),
                          int(li.narrow) | int(li.dont_use) << 1 | int(li.shortcut) << 2, li.length])
    return {"nodes": nodes, "links": links, "node_keys": [[a, i] for a, i in order]}, allnodes, idx


def traffic_lights_for(roads: dict, allnodes, idx, props: list) -> list[dict]:
    """Traffic-light junctions: stop nodes (special 15) -> the first junction
    node ahead (<= 40 m along vehicle links) -> two phases by approach axis."""
    nodes = roads["nodes"]
    out_adj = defaultdict(list)
    for a, b, fwd, back, *_ in roads["links"]:
        if fwd:
            out_adj[a].append(b)
    junc_stops = defaultdict(list)
    for i, n in enumerate(nodes):
        if n[4] != 15:
            continue
        # walk forward to the junction node
        seen = {i}
        frontier = [(i, 0.0)]
        found = None
        while frontier and found is None:
            cur, d = frontier.pop(0)
            for nb in out_adj[cur]:
                if nb in seen:
                    continue
                seen.add(nb)
                dd = d + math.dist(nodes[cur][:2], nodes[nb][:2])
                if dd > 40.0:
                    continue
                if nodes[nb][5] & 1:
                    found = nb
                    break
                frontier.append((nb, dd))
        if found is not None:
            junc_stops[found].append(i)
    out = []
    for j, stops in sorted(junc_stops.items()):
        jx, jy = nodes[j][0], nodes[j][1]
        angs = [math.atan2(jy - nodes[s][1], jx - nodes[s][0]) for s in stops]
        axis = angs[0]
        phases = []
        for a in angs:
            dd = abs(((a - axis + math.pi / 2) % math.pi) - math.pi / 2)
            phases.append(0 if dd < math.pi / 4 else 1)
        near = [{"name": nm, "pos": [round(p[0], 2), round(p[1], 2), round(p[2], 2)], "rot": [round(x, 4) for x in r]}
                for nm, p, r in props if math.hypot(p[0] - jx, p[1] - jy) < 30.0]
        lamps = []
        for nm, p, r in props:
            if math.hypot(p[0] - jx, p[1] - jy) >= 30.0:
                continue
            qe = (-r[0], -r[1], -r[2], r[3])  # stored inverted (FORMATS.md, "Entity rotation")
            for (ax, ay, az), (fx, fy, fz), kind in lamp_anchors(nm):
                o = _quat_rotate(qe, (ax, ay, az))
                f = _quat_rotate(qe, (fx, fy, fz))
                lamps.append([round(p[0] + o[0], 3), round(p[1] + o[1], 3), round(p[2] + o[2], 3),
                              round(f[0], 3), round(f[1], 3), round(f[2], 3), kind])
        out.append({"junction": j, "stops": stops, "phase": phases, "props": near, "lamps": lamps})
    return out


# ---------------------------------------------------------------------------
# junction data (YND junction records and the right-of-way node flags): a sidecar to the tiles

# per-node bits of a junctions row (the runtime keeps them in PopData.node_flags << JUNC_SHIFT)
JX_CANNOT_GO_LEFT = 1
JX_NO_BIG = 2
JX_SLIP = 4
JX_KEEP_LEFT = 8
JX_KEEP_RIGHT = 16
JX_RECORD = 32


def junction_ext(n) -> int:
    """The junction-row bits of a YND node (0: nothing to export)."""
    return (JX_CANNOT_GO_LEFT * int(n.cannot_go_left) | JX_NO_BIG * int(n.no_big_vehicles) | JX_SLIP * int(n.slip_road)
            | JX_KEEP_LEFT * int(n.keep_left) | JX_KEEP_RIGHT * int(n.keep_right)
            | JX_RECORD * int(n.jrec is not None and n.is_junction))


def junction_row(n) -> list | None:
    """[area, id, bits] or [area, id, bits, x0, y0, x1, y1, min z, max z] (the record's box) for a vehicle node with
    anything to say; None otherwise. A record on a node without the junction flag (118 on the island) is left out."""
    if not n.vehicle:
        return None
    ext = junction_ext(n)
    if ext == 0:
        return None
    row = [int(n.area), int(n.id), ext]
    if ext & JX_RECORD:
        x0, y0, x1, y1 = n.jrec.box
        row += [round(x0, 2), round(y0, 2), round(x1, 2), round(y1, 2), round(n.jrec.min_z, 2), round(n.jrec.max_z, 2)]
    return row


def junction_tiles(allnodes: dict, tile: float, margin: float) -> dict[str, list]:
    """Junction rows by tile name (``t<i>_<j>``): every row whose node lies in the tile or its margin."""
    out: dict[str, list] = defaultdict(list)
    for _k, n in sorted(allnodes.items()):
        row = junction_row(n)
        if row is None:
            continue
        x, y = n.pos[0], n.pos[1]
        for i in range(int(math.floor((x - margin) / tile)), int(math.floor((x + margin) / tile)) + 1):
            for j in range(int(math.floor((y - margin) / tile)), int(math.floor((y + margin) / tile)) + 1):
                out[f"t{i}_{j}"].append(row)
    return dict(out)


# ---------------------------------------------------------------------------
# junction templates (traffic round 11-02 b): the game's own traffic-light plans, ``data/levels/gta5/junctions.xml``
# (``CJunctionTemplateArray``; update.rpf's copy over common.rpf's). A plain XML meta file whose element names say what
# each value is: per junction its node positions (1-2), entrances (the approach's light stop node position, iPhase,
# fStoppingDistance, bCanTurnRightOnRedLight, bLeftLaneIsAheadOnly, bRightLaneIsRightOnly, iLeftFilterLanePhase),
# iNumPhases and PhaseTimings (fStartTime, fDuration), fPhaseOffset. Arrays are fixed size; the counts say how many
# entries are used.

JUNCTIONS_XML = [("update/update.rpf", "common/data/levels/gta5/junctions.xml"), ("common.rpf", "data/levels/gta5/junctions.xml")]

# entrance bits of a template row
JT_RIGHT_ON_RED = 1
JT_LEFT_AHEAD_ONLY = 2
JT_RIGHT_RIGHT_ONLY = 4


def parse_junction_templates(text: str | bytes) -> list[dict]:
    """The templates of a junctions.xml: [{flags, nodes: [(x, y, z)], phases: [(start, duration)], offset, search,
    entrances: [{pos, phase, stop, right_on_red, left_ahead_only, right_right_only, left_filter}]}]. Unused array
    slots (past the counts) are dropped."""
    import xml.etree.ElementTree as ET

    root = ET.fromstring(text)
    out: list[dict] = []
    entries = root.find("Entries")
    if entries is None:
        return out

    def val(el, tag: str, default: str = "0") -> str:
        e = el.find(tag)
        return e.get("value", default) if e is not None else default

    for it in entries:
        nn = int(val(it, "iNumJunctionNodes"))
        ne = int(val(it, "iNumEntrances"))
        nph = int(val(it, "iNumPhases"))
        txt = (it.find("vJunctionNodePositions").text or "") if it.find("vJunctionNodePositions") is not None else ""
        f = [float(x) for x in txt.split()]
        nodes = [tuple(f[k * 3:k * 3 + 3]) for k in range(min(nn, len(f) // 3))]
        ents = []
        for e in list(it.find("Entrances") if it.find("Entrances") is not None else [])[:ne]:
            p = e.find("vNodePosition")
            ents.append({"pos": (float(p.get("x")), float(p.get("y")), float(p.get("z"))),
                         "phase": int(val(e, "iPhase")), "stop": float(val(e, "fStoppingDistance")),
                         "right_on_red": val(e, "bCanTurnRightOnRedLight", "false") == "true",
                         "left_ahead_only": val(e, "bLeftLaneIsAheadOnly", "false") == "true",
                         "right_right_only": val(e, "bRightLaneIsRightOnly", "false") == "true",
                         "left_filter": int(val(e, "iLeftFilterLanePhase", "-1"))})
        phases = [(float(val(p, "fStartTime")), float(val(p, "fDuration")))
                  for p in list(it.find("PhaseTimings") if it.find("PhaseTimings") is not None else [])[:nph]]
        out.append({"flags": int(val(it, "iFlags")), "nodes": nodes, "entrances": ents, "phases": phases,
                    "offset": float(val(it, "fPhaseOffset")), "search": float(val(it, "fSearchDistance"))})
    return out


def template_rows(templates: list[dict], allnodes: dict, tol: float = 1.0) -> tuple[list[list], dict]:
    """Templates matched onto the YND: ``[jarea, jid, offset, [durations], [[area, id, x, y, phase, stop, bits,
    left_filter], ...]]`` per template with phases whose first junction node is a YND vehicle junction node within
    ``tol`` m (in plan, 3 m in height). An entrance's node is the vehicle node at its position (the light's stop node);
    one not found keeps its position with area / id -1 (the runtime matches it by position). Stats too."""
    grid: dict[tuple[int, int], list] = defaultdict(list)
    for k, n in allnodes.items():
        if n.vehicle:
            grid[(int(math.floor(n.pos[0] / 8.0)), int(math.floor(n.pos[1] / 8.0)))].append(n)

    def near(p, junction: bool):
        best, bd = None, tol
        gx, gy = int(math.floor(p[0] / 8.0)), int(math.floor(p[1] / 8.0))
        for i in (gx - 1, gx, gx + 1):
            for j in (gy - 1, gy, gy + 1):
                for n in grid.get((i, j), []):
                    if junction and not n.is_junction:
                        continue
                    d = math.hypot(n.pos[0] - p[0], n.pos[1] - p[1])
                    if d <= bd and abs(n.pos[2] - p[2]) < 3.0:
                        best, bd = n, d
        return best

    rows: list[list] = []
    st = Counter()
    for t in templates:
        if not t["phases"] or not t["nodes"] or not t["entrances"]:
            st["no_phases"] += 1
            continue
        j = near(t["nodes"][0], True)
        if j is None:
            st["junction_unmatched"] += 1
            continue
        ents = []
        for e in t["entrances"]:
            n = near(e["pos"], False)
            st["entrances"] += 1
            if n is None:
                st["entrance_unmatched"] += 1
            bits = (JT_RIGHT_ON_RED * int(e["right_on_red"]) | JT_LEFT_AHEAD_ONLY * int(e["left_ahead_only"])
                    | JT_RIGHT_RIGHT_ONLY * int(e["right_right_only"]))
            ents.append([int(n.area) if n else -1, int(n.id) if n else -1, round(e["pos"][0], 2), round(e["pos"][1], 2),
                         int(e["phase"]), round(e["stop"], 2), bits, int(e["left_filter"])])
        rows.append([int(j.area), int(j.id), round(t["offset"], 2), [round(d, 2) for _s, d in t["phases"]], ents])
        st["templates"] += 1
    return rows, dict(st)


def load_junction_templates(ac: ArchiveCache) -> list[dict]:
    for loc in JUNCTIONS_XML:
        try:
            return parse_junction_templates(ac.read(loc))
        except FileNotFoundError:
            continue
    return []


def template_tiles(rows: list[list], allnodes: dict, tile: float, margin: float) -> dict[str, list]:
    """Template rows by tile name: every row whose junction node lies in the tile or its margin."""
    out: dict[str, list] = defaultdict(list)
    for r in rows:
        n = allnodes.get((r[0], r[1]))
        if n is None:
            continue
        x, y = n.pos[0], n.pos[1]
        for i in range(int(math.floor((x - margin) / tile)), int(math.floor((x + margin) / tile)) + 1):
            for j in range(int(math.floor((y - margin) / tile)), int(math.floor((y + margin) / tile)) + 1):
                out[f"t{i}_{j}"].append(r)
    return dict(out)


def export_junctions(out: str, log=print) -> dict:
    """``junctions/t<i>_<j>.json`` beside the tiles' ``areas/``: per tile ``{"nodes": rows}`` (junction_row), keyed
    by YND (area, id) as the tiles' node_keys, and ``"templates"`` (template_rows: the game's traffic-light plans of
    junctions.xml at the tile's junctions). A sidecar, so the tiles (and the deltas built over them) stay as they
    are; the runtime reads it with a tile when it exists (PopData._merge_junctions)."""
    from pop_listing import load_listing  # type: ignore

    t0 = time.time()
    root = Path(out)
    (root / "junctions").mkdir(parents=True, exist_ok=True)
    ac = ArchiveCache()
    listing = load_listing()
    allnodes = _load_ynds(ac, listing, 0.0, 0.0, 8192.0 * 1.415)
    # (a tile's roads keep the far ends of links leaving it: up to a link's length past the margin)
    tiles = junction_tiles(allnodes, TILE, TILE_MARGIN + 80.0)
    trows, tst = template_rows(load_junction_templates(ac), allnodes)
    ttiles = template_tiles(trows, allnodes, TILE, TILE_MARGIN + 80.0)
    rows = 0
    for name in sorted(set(tiles) | set(ttiles)):
        doc: dict = {"nodes": tiles.get(name, [])}
        if name in ttiles:
            doc["templates"] = ttiles[name]
        (root / "junctions" / f"{name}.json").write_text(json.dumps(doc, separators=(",", ":")))
        rows += len(doc["nodes"])
    veh = [n for n in allnodes.values() if n.vehicle]
    st = {"tiles": len(set(tiles) | set(ttiles)), "rows": rows, "nodes": len(veh),
          "records": sum(1 for n in veh if n.jrec is not None and n.is_junction),
          "cannot_go_left": sum(1 for n in veh if n.cannot_go_left), "templates": tst, "seconds": round(time.time() - t0, 1)}
    log(f"junctions: {st} -> {root}")
    return st


def _lanes_in(roads: dict) -> Counter:
    """Lanes ending at each node, counted as PopData._load_roads builds them
    (forward lanes of non-shortcut links between vehicle nodes that are not
    switched off)."""
    nodes = roads["nodes"]
    out: Counter = Counter()
    for a, b, fwd, _back, _off, fl, _ln in roads["links"]:
        if not fwd or fl & 4:
            continue
        if not (nodes[a][5] & 32 and nodes[b][5] & 32) or nodes[a][5] & 2 or nodes[b][5] & 2:
            continue
        out[b] += fwd
    return out


def export_lamps(out: str | None = None) -> dict:
    """Every traffic-light junction of the island, for the world's lamps
    outside the population areas (step 1 round 7: Paleto Bay's heads were dark,
    the areas cover Legion and Grove Street only). ``lamps.json``: per junction
    a stable id (YND area << 16 | node id, the phase offset), its position, the
    stop nodes (position, phase, lanes in) and the lamp anchors of the
    traffic-light props within 30 m (as ``areas/*.json`` ``lights``)."""
    from pop_listing import load_listing  # type: ignore

    from population import traffic_light_entities  # type: ignore

    t0 = time.time()
    root = Path(out) if out else OUT
    root.mkdir(parents=True, exist_ok=True)
    ac = ArchiveCache()
    listing = load_listing()
    props = traffic_light_entities()
    # the whole map: the YND grid is 32 x 32 areas of 512 m from (-8192, -8192)
    roads, allnodes, idx = roads_for(ac, listing, 0.0, 0.0, 8192.0 * 1.415)
    lights = traffic_lights_for(roads, allnodes, idx, props)
    lin = _lanes_in(roads)
    keys = roads["node_keys"]
    nodes = roads["nodes"]
    js = []
    for L in lights:
        j = L["junction"]
        js.append({"id": (int(keys[j][0]) << 16) | int(keys[j][1]), "pos": nodes[j][:3],
                   "stops": [nodes[s][:3] + [int(ph), int(lin.get(s, 0))] for s, ph in zip(L["stops"], L["phase"])],
                   "lamps": L["lamps"]})
    doc = {"junctions": js}
    (root / "lamps.json").write_text(json.dumps(doc, separators=(",", ":")))
    used = sum(len(j["lamps"]) for j in js)
    st = {"junctions": len(js), "lamps": used, "props": len(props), "seconds": round(time.time() - t0, 1)}
    print(f"lamps: {st}")
    return st


# CCarGen member name hashes on this install (they are not joaat of the
# CodeWalker names; identified by the member order of CodeWalker's CCarGen,
# position / orientX / orientY / perpendicularLength / carModel / flags /
# bodyColorRemap1-4 / popGroup / livery, and their values: orientX/Y a
# ~3-6 m vector, perpendicularLength ~3 m, the remaps and livery -1)
_CG_ORIENT_X = "0x2BD275D1"
_CG_ORIENT_Y = "0x3A6112D6"
_CG_CAR_MODEL = "0xBD4E0111"
_CG_POP_GROUP = "0x36523B47"


def parked_for(ac: ArchiveCache, cx: float, cy: float, radius: float) -> list[list]:
    """Car generators (``CMapData.carGenerators``, ``CCarGen``: position,
    orientX / orientY = the car's forward half-length vector, perpendicularLength,
    carModel (0 = the zone's car groups), flags, bodyColorRemap1-4, popGroup,
    livery) of the active story-mode ymaps around the area: the parked cars.
    -> [[x, y, z, heading, model hash, flags, popGroup hash]]."""
    from .meta import Meta

    ylist = json.loads((cache_dir() / "gta5_ymaps.json").read_text())
    ylist = ylist["ymaps"] if isinstance(ylist, dict) else ylist
    active = set(int(x) for x in json.loads((cache_dir() / "gta5_active_ymaps.json").read_text()).get("active", []))
    out = []
    seen = set()
    for i, ym in enumerate(ylist):
        if i not in active:
            continue
        mn, mx = ym["smin"], ym["smax"]
        if mx[0] < cx - radius or mn[0] > cx + radius or mx[1] < cy - radius or mn[1] > cy + radius:
            continue
        r = ac.read(tuple(ym["loc"]))
        if isinstance(r, (bytes, bytearray)):
            continue
        m = Meta(r.system, r.graphics)
        cg = m.root().values.get("carGenerators")
        if cg is None or not getattr(cg, "count", 0):
            continue
        for g in m.array(cg):
            v = g.values
            p = v["position"]
            if math.hypot(p[0] - cx, p[1] - cy) > radius:
                continue
            key = (round(p[0], 1), round(p[1], 1))
            if key in seen:
                continue
            seen.add(key)
            ox, oy = float(v.get("orientX", v.get(_CG_ORIENT_X, 0.0))), float(v.get("orientY", v.get(_CG_ORIENT_Y, 1.0)))
            out.append([round(p[0], 2), round(p[1], 2), round(p[2], 2), round(math.atan2(-ox, oy), 4),
                        int(v.get("carModel", v.get(_CG_CAR_MODEL, 0)) or 0) & 0xFFFFFFFF, int(v.get("flags", 0) or 0),
                        int(v.get("popGroup", v.get(_CG_POP_GROUP, 0)) or 0) & 0xFFFFFFFF])
    return out


def driver_seat_clips(ac: ArchiveCache, pd: "PopData", vehicles: list[str]) -> dict:
    """The driver's seated clip per vehicle, as the game picks it:
    vehicles.meta ``layout`` -> vehiclelayouts.meta CVehicleLayoutInfo, first
    seat's SeatAnimInfo -> CVehicleSeatAnimInfo.InsideClipSetMap ->
    CClipSetMap's first ClipSetId -> clip_sets.ymt -> clip dictionary.
    -> {model: {"dict": name, "clip": "sit", "layout": name}}."""
    import xml.etree.ElementTree as ET

    root = ET.fromstring(ac.read(("update/update.rpf", "common/data/ai/vehiclelayouts.meta")).decode("utf-8", "replace"))
    items = {}
    for lst in root:
        for it in lst:
            n = it.findtext("Name")
            if n:
                items[n.strip()] = it
    out = {}
    for m in vehicles:
        vj = REPO_ROOT / "gamedata" / "vehicles" / m / "vehicle.json"
        if not vj.is_file():
            continue
        layout = json.loads(vj.read_text()).get("vehicle", {}).get("layout", "")
        li = items.get(layout)
        seat = li.find("Seats/Item/SeatAnimInfo") if li is not None else None
        sa = items.get(seat.get("ref", "")) if seat is not None else None
        icm = sa.find("InsideClipSetMap") if sa is not None else None
        cm = items.get(icm.get("ref", "")) if icm is not None else None
        csid = cm.findtext("Maps/Item/ClipSetId") if cm is not None else None
        r = pd.clip_of_set(csid.strip()) if csid else None
        if r:
            out[m] = {"dict": r[0], "clip": "sit", "layout": layout, "clip_set": csid.strip()}
    return out


_LAMPS: dict[str, list] = {}


def lamp_anchors(archetype: str) -> list:
    """Signal-lamp anchors of a traffic light prop, in the prop frame: the
    ``traffic_light_<n>`` bones (front face of each signal head; the head's
    geometry faces -Y) and ``Ped_Walk_Box`` (the walk sign), each as
    (position, facing, kind 0 vehicle head / 1 walk sign). From the prop
    fragment's own skeleton (bind pose)."""
    if archetype in _LAMPS:
        return _LAMPS[archetype]
    from export_gltf import Resolver  # type: ignore

    out = []
    try:
        d, _a, _n = Resolver().drawable(archetype)
        sk = d.skeleton
        if sk is not None:
            absm = sk.absolute()
            for i, b in enumerate(sk.bones):
                n = b.name.lower()
                kind = 0 if n.startswith("traffic_light_") else (1 if n == "ped_walk_box" else -1)
                if kind < 0:
                    continue
                m = absm[i]
                fwd = -m[:3, 1]
                out.append(((float(m[0, 3]), float(m[1, 3]), float(m[2, 3])),
                            (float(fwd[0]), float(fwd[1]), float(fwd[2])), kind))
    except Exception as ex:  # noqa: BLE001
        print(f"  lamps of {archetype}: {type(ex).__name__}: {ex}")
    _LAMPS[archetype] = out
    return out


# ---------------------------------------------------------------------------
# ped network


KERB_RINGS = 2
KERB_MAX_EXT = 4.0


def kerb_polygons(meshes: dict) -> dict:
    """Pavements with neither the footpath flag nor a ped density (Grove
    Street's cul-de-sac, where the game's peds walk): the polygons up to
    KERB_RINGS edges away from a road polygon (flags1 & F1_ROAD), each at most
    KERB_MAX_EXT m across (pavement strips, not yards) and within 0.6 m of the
    height of the polygon it was reached from; never roads, water, underground
    or interiors. Derived (FITTED), marked foot = 2 in the walk nodes.
    -> {area id: bool mask}."""
    out = {aid: np.zeros(len(nm.polys), dtype=bool) for aid, nm in meshes.items()}
    cen = {aid: nm.centroids() for aid, nm in meshes.items()}
    def eligible(aid: int, i: int) -> bool:
        nm = meshes[aid]
        f0 = int(nm.polys["flags0"][i])
        f1 = int(nm.polys["flags1"][i])
        if (f1 & F1_ROAD) or (f0 & (F0_UNDERGROUND | F0_WATER)) or (f1 & F1_INTERIOR) or (f0 & F0_FOOTPATH) or (f1 & 7):
            return False
        v = nm.poly_vertices(i)
        return float(np.max(np.linalg.norm(v[:, :2] - cen[aid][i][:2], axis=1))) <= KERB_MAX_EXT
    frontier = []
    for aid, nm in meshes.items():
        road = np.nonzero(nm.polys["flags1"] & F1_ROAD)[0]
        for i in road:
            frontier.append((aid, int(i)))
    seen = set(frontier)
    for _ring in range(KERB_RINGS):
        nxt = []
        for aid, i in frontier:
            for nb in meshes[aid].poly_neighbours(i):
                if nb in seen or nb[0] not in meshes:
                    continue
                seen.add(nb)
                if abs(float(cen[nb[0]][nb[1]][2]) - float(cen[aid][i][2])) > 0.6 or not eligible(*nb):
                    continue
                out[nb[0]][nb[1]] = True
                nxt.append(nb)
        frontier = nxt
    return out


# Stability round 15: round 14's runtime kerb rule (scripts/population/pop_data.gd walk_blocked) at export time.
# popexport.kerb_polygons (FITTED) also took the strips beside the freeways, which carry neither the footpath flag
# nor a ped density; the game's peds keep off highways (YND highway nodes) and off the vehicle lanes. A kerb node
# (foot 2, density 0) within KERB_HIGHWAY_M of a highway lane's centre line, or within IN_LANE_M of any lane's, is
# left out with its edges; footpath nodes (foot 1, the YND crossings among them) and density nodes stay. The lanes
# are the runtime's (PopData._load_roads: LANE_WIDTH / NARROW, the link's lane offset, vehicle nodes only, no
# shortcuts or switched-off nodes).
KERB_HIGHWAY_M = 8.0
IN_LANE_M = 1.6       # half a lane less the kerb's own width (INFERRED, as the runtime)
KERB_LANE_DZ = 3.0    # a lane more than this above / below the node is another level (bridges, ramps)
LANE_WIDTH = 5.4
LANE_WIDTH_NARROW = 4.0
NODE_HIGHWAY = 4      # roads_for node flags: bit 2 highway, bit 1 switched off, bit 5 vehicle node
NODE_SWITCHED_OFF = 2
NODE_VEHICLE = 32


def lane_segments(roads: dict) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The roads' traffic lanes as the runtime builds them: (a (N, 3), b (N, 3), highway (N,)) in GTA coordinates."""
    nodes = roads["nodes"]
    a_out, b_out, hw_out = [], [], []
    for ln in roads["links"]:
        ia, ib, fwd, back, off, lflags = int(ln[0]), int(ln[1]), int(ln[2]), int(ln[3]), float(ln[4]), int(ln[5])
        if fwd == 0 or (lflags & 4):
            continue
        fa, fb = int(nodes[ia][5]), int(nodes[ib][5])
        if not (fa & NODE_VEHICLE) or not (fb & NODE_VEHICLE) or (fa & NODE_SWITCHED_OFF) or (fb & NODE_SWITCHED_OFF):
            continue
        w = LANE_WIDTH_NARROW if (lflags & 1) else LANE_WIDTH
        pa = np.array(nodes[ia][:3], dtype=np.float64)
        pb = np.array(nodes[ib][:3], dtype=np.float64)
        d = pb[:2] - pa[:2]
        dl = float(np.hypot(d[0], d[1]))
        if dl < 0.1:
            continue
        d /= dl
        right = np.array([d[1], -d[0], 0.0])   # right of travel (the runtime's dir x up in Godot axes)
        half = (fwd + back) * w * 0.5
        inner = off * w - (half if back == 0 else 0.0)
        hw = bool((fa & NODE_HIGHWAY) or (fb & NODE_HIGHWAY))
        for k in range(fwd):
            o = inner + (k + 0.5) * w
            a_out.append(pa + right * o)
            b_out.append(pb + right * o)
            hw_out.append(hw)
    if not a_out:
        return np.zeros((0, 3)), np.zeros((0, 3)), np.zeros(0, dtype=bool)
    return np.array(a_out), np.array(b_out), np.array(hw_out, dtype=bool)


def kerb_blocked(walk: dict, roads: dict) -> np.ndarray:
    """Mask of the walk nodes the kerb rule leaves out (see KERB_HIGHWAY_M)."""
    nodes = walk["nodes"]
    out = np.zeros(len(nodes), dtype=bool)
    cand = [i for i, n in enumerate(nodes) if len(n) > 5 and int(n[5]) == 2 and int(n[4]) <= 0]
    if not cand:
        return out
    a, b, hw = lane_segments(roads)
    if not len(a):
        return out
    ab = b - a
    ab2 = np.maximum(np.einsum("ij,ij->i", ab, ab), 1e-12)
    lo = np.minimum(a[:, :2], b[:, :2]) - KERB_HIGHWAY_M
    hi = np.maximum(a[:, :2], b[:, :2]) + KERB_HIGHWAY_M
    for i in cand:
        p = np.array(nodes[i][:3], dtype=np.float64)
        near = np.nonzero((p[0] >= lo[:, 0]) & (p[0] <= hi[:, 0]) & (p[1] >= lo[:, 1]) & (p[1] <= hi[:, 1]))[0]
        if not len(near):
            continue
        t = np.clip(np.einsum("ij,ij->i", p - a[near], ab[near]) / ab2[near], 0.0, 1.0)
        q = a[near] + ab[near] * t[:, None]
        same_level = np.abs(q[:, 2] - p[2]) <= KERB_LANE_DZ
        dist = np.hypot(q[:, 0] - p[0], q[:, 1] - p[1])
        if np.any(same_level & ((dist < IN_LANE_M) | (hw[near] & (dist < KERB_HIGHWAY_M)))):
            out[i] = True
    return out


def drop_blocked_kerb(walk: dict, roads: dict) -> tuple[dict, int]:
    """The walk network without the kerb nodes kerb_blocked marks (their edges go with them), re-indexed."""
    blocked = kerb_blocked(walk, roads)
    n_out = int(blocked.sum())
    if not n_out:
        return walk, 0
    keep = [i for i in range(len(walk["nodes"])) if not blocked[i]]
    re_ = {k: i for i, k in enumerate(keep)}
    out = dict(walk)
    out["nodes"] = [walk["nodes"][k] for k in keep]
    out["edges"] = [[re_[a], re_[b]] for a, b in walk["edges"] if a in re_ and b in re_]
    out["crossings"] = [[re_[a], re_[b], c] for a, b, c in walk.get("crossings", []) if a in re_ and b in re_]
    return out, n_out


def walk_for(ac, listing, cx, cy, radius, allnodes_ynd, mesh_cache: dict | None = None):
    """``mesh_cache``: parsed navmeshes by file name, shared between calls (export_tiles)."""
    have = {(e.lower()): (a, e) for a, e, _v, _s in listing["paths"] if a.startswith("x64f.rpf") and e.startswith("navmesh[")}
    meshes = {}
    x0 = int((cx - radius - GRID_ORIGIN) // CELL_SIZE)
    x1 = int((cx + radius - GRID_ORIGIN) // CELL_SIZE)
    y0 = int((cy - radius - GRID_ORIGIN) // CELL_SIZE)
    y1 = int((cy + radius - GRID_ORIGIN) // CELL_SIZE)
    for ix in range(x0, x1 + 1):
        for iy in range(y0, y1 + 1):
            fn = f"navmesh[{ix * 3}][{iy * 3}].ynv"
            loc = have.get(fn)
            if loc:
                if mesh_cache is not None and fn in mesh_cache:
                    nm = mesh_cache[fn]
                else:
                    nm = parse_ynv(ac.read(loc))
                    if mesh_cache is not None:
                        mesh_cache[fn] = nm
                meshes[nm.area_id] = nm
    kerb = kerb_polygons(meshes)
    nodes = []
    key = {}
    for aid, nm in meshes.items():
        f0 = nm.polys["flags0"]
        f1 = nm.polys["flags1"]
        # walkable for ambient peds: footpath polygons (flags0 & 4), plus polygons
        # with a ped density (flags1 bits 0-2, our reading: CodeWalker calls them
        # "underground unk"; they are 0 on 97 % of footpath and road polygons and
        # 1-7 on plazas and residential pavements such as Grove Street's, which
        # carry no footpath flag); never roads, water, underground or interiors
        dens = f1 & 7
        # the footpath flag wins over flags1 bit 10 ("road"): 21 % of the footpath
        # polygons carry both (the pavements along Legion Square's avenues, flags1
        # 0x4600); density-only polygons still never on a road polygon
        ok = (((f0 & F0_FOOTPATH) != 0) | ((dens > 0) & ((f1 & F1_ROAD) == 0))) \
            & ((f0 & (F0_UNDERGROUND | F0_WATER)) == 0) & ((f1 & F1_INTERIOR) == 0)
        cen = nm.centroids()
        ok = ok | kerb.get(aid, np.zeros(len(ok), dtype=bool))
        for i in np.nonzero(ok)[0]:
            c = cen[i]
            if math.hypot(c[0] - cx, c[1] - cy) > radius:
                continue
            key[(aid, int(i))] = len(nodes)
            v = nm.poly_vertices(int(i))
            ext = float(np.max(np.linalg.norm(v[:, :2] - c[:2], axis=1)))
            foot = 1 if (f0[i] & F0_FOOTPATH) != 0 else (2 if kerb.get(aid) is not None and kerb[aid][i] else 0)
            nodes.append([round(float(c[0]), 2), round(float(c[1]), 2), round(float(c[2]), 2), round(ext, 2),
                          int(dens[i]), foot])
    edges = set()
    for (aid, i), a in key.items():
        for nb in meshes[aid].poly_neighbours(i):
            b = key.get(nb)
            if b is not None and b != a:
                edges.add((min(a, b), max(a, b)))
    # small islands of density-only polygons (front yards, driveways: < 25
    # polygons and no footpath polygon) are left out: peds would pace in them
    adj = defaultdict(list)
    for a, b in edges:
        adj[a].append(b)
        adj[b].append(a)
    comp = [-1] * len(nodes)
    keep_node = [True] * len(nodes)
    for s0 in range(len(nodes)):
        if comp[s0] >= 0:
            continue
        stack, members = [s0], []
        comp[s0] = s0
        while stack:
            u = stack.pop()
            members.append(u)
            for v in adj[u]:
                if comp[v] < 0:
                    comp[v] = s0
                    stack.append(v)
        if len(members) < 25 and not any(nodes[m][5] for m in members):
            for m in members:
                keep_node[m] = False
    remap = {}
    kept = []
    for i, n in enumerate(nodes):
        if keep_node[i]:
            remap[i] = len(kept)
            kept.append(n)
    nodes = kept
    edges = {(remap[a], remap[b]) for a, b in edges if a in remap and b in remap}
    # YND ped crossing nodes: joined to the nearest footpath node and to each other
    pts = np.array([n[:2] for n in nodes], dtype=np.float64) if nodes else np.zeros((0, 2))
    cross_nodes = {}
    crossings = []
    for k, n in allnodes_ynd.items():
        if n.special not in (10, 18) or math.hypot(n.pos[0] - cx, n.pos[1] - cy) > radius:
            continue
        if not len(pts):
            break
        d = np.hypot(pts[:, 0] - n.pos[0], pts[:, 1] - n.pos[1])
        j = int(np.argmin(d))
        ci = len(nodes)
        nodes.append([round(n.pos[0], 2), round(n.pos[1], 2), round(n.pos[2], 2), 0.5, 0, 1])
        cross_nodes[k] = ci
        if d[j] < 8.0:
            edges.add((min(ci, j), max(ci, j)))
    for k, n in allnodes_ynd.items():
        a = cross_nodes.get(k)
        if a is None:
            continue
        for la, ln, _ in n.links:
            b = cross_nodes.get((la, ln))
            if b is not None and a < b:
                crossings.append([a, b, int(n.special == 18)])
                edges.add((a, b))
    return {"nodes": nodes, "edges": sorted(edges), "crossings": crossings, "meshes": sorted(meshes)}


# ---------------------------------------------------------------------------
# scenario points


def region_files(listing: dict, include_base: bool) -> list[tuple[str, str]]:
    """The story level's scenario region files (``levels/gta5/scenario/*.ymt``). ``include_base``: the base archives'
    regions too, the update's copy replacing the base one by file name (as ``vehchains`` reads them). The update
    carries only 62 of the 143 regions; the other 81 (``mountchiliad``, ``raton_canyon``, ``cassidy_creek``, the five
    ``countryside*`` ...) are base-only (vehicles and wildlife round 10-31). No prologue (North Yankton), no manifest,
    no DLC packs."""
    files: dict[str, tuple[str, str]] = {}
    for a, e, _v, _s in listing["meta"]:
        el = e.lower()
        if "/scenario/" not in el or not el.endswith(".ymt"):
            continue
        upd = a.startswith("update/update.rpf")
        if not include_base:
            if upd:
                files[el] = (a, e)
            continue
        if "levels/gta5/" not in el or "dlcpacks" in a.lower():
            continue
        fn = el.rsplit("/", 1)[-1]
        if fn in ("sp_manifest.ymt", "prologue.ymt"):
            continue
        if fn not in files or upd:
            files[fn] = (a, e)
    return [files[k] for k in sorted(files)]


# Countryside scenario peds (10-31): the popzone labels (popzone.ipl) outside the City of Los Santos: Blaine County and
# the county land around the city (Chumash, Banham Canyon, the Tongva hills, Tataviam, Palomino Highlands, the NOOSE
# site ...). OURS: the game's own city / countryside split (GET_HASH_OF_MAP_AREA_AT_COORDS) is code, not data.
COUNTY_LABELS = frozenset(s.lower() for s in (
    "Alamo", "ArmyB", "BhamCa", "BradP", "BradT", "CANNY", "CCreak", "CHU", "CMSW", "CalafB", "Desrt", "ELGorL",
    "Galfish", "GrapeS", "Greatc", "Harmo", "HumLab", "Jail", "LAGO", "LDam", "LAct", "MTChil", "MTGordo", "MTJose",
    "NCHU", "Noose", "PalCov", "PalFor", "PalHigh", "Paleto", "Palmpow", "ProcoB", "RTRAK", "SanChia", "Sandy", "Slab",
    "Tatamo", "TongvaH", "TongvaV", "WindF", "Zancudo", "zQ_UAR"))
# the sea's boxes run along every coast (city beaches too): a point there goes with its region's vote
OCEAN_LABELS = frozenset({"oceana"})
# which of the base-only regions' points the people's export takes: "country" (the user's 10-31 approval: the
# countryside's scenario peds; the base-only city regions, alta / hawick / davis / little_seoul / the Vespucci beaches
# ..., stay out: a decision for the lead), "all" (every story region, as the game), "update" (before 10-31)
PEOPLE_BASE_SCOPE = "country"


def _county_point(pd: PopData, x: float, y: float) -> bool | None:
    """True / False: the smallest popzone box under (x, y) is a county / city one; None: the sea or no box."""
    z = pop.zone_at(pd.zones, x, y)
    if z is None or z.label.lower() in OCEAN_LABELS:
        return None
    return z.label.lower() in COUNTY_LABELS


def scope_region_points(pd: PopData, points: list, scope: str) -> list:
    """A base-only region's points kept by ``scope`` ("all", "country", "update"). "country": the points in a county
    popzone box, and those in the sea's boxes or in none when most of the region's other points are county ones."""
    if scope == "all":
        return list(points)
    if scope == "update":
        return []
    if scope != "country":
        raise ValueError(f"scope {scope!r}")
    kind = [_county_point(pd, p.pos[0], p.pos[1]) for p in points]
    county = sum(1 for k in kind if k is True)
    city = sum(1 for k in kind if k is False)
    vote = county > city
    return [p for p, k in zip(points, kind) if k is True or (k is None and vote)]


def base_only_region_names(listing: dict) -> set[str]:
    """File names of the story regions only the base archives carry (81 of the 143)."""
    upd = {e.lower().rsplit("/", 1)[-1] for _a, e in region_files(listing, False)}
    return {e.lower().rsplit("/", 1)[-1] for _a, e in region_files(listing, True)} - upd


def _region_points(pd: PopData, cx, cy, radius, include_base: bool = True, scope: str = "all",
                   base_only: bool = False) -> list[pop.ScenarioPoint]:
    """Scenario region points within ``radius`` of (cx, cy), from every story region (base + update, the update's
    copy winning; ``include_base`` False: the update's 62 only, the people's set before 10-31). ``scope`` filters
    the base-only regions' points (``scope_region_points``): the animals take "all", the people PEOPLE_BASE_SCOPE
    (FORMATS "Countryside scenario peds (10-31)"). ``base_only``: those regions' points alone."""
    pts = []
    base_names = base_only_region_names(pd.listing) if include_base else set()
    for a, e in region_files(pd.listing, include_base):
        is_base = e.lower().rsplit("/", 1)[-1] in base_names
        if base_only and not is_base:
            continue
        r = pd.ac.read((a, e))
        if isinstance(r, (bytes, bytearray)):
            continue
        reg = pop.parse_scenario_region(Meta(r.system, r.graphics), pd.scenario_vehicle_types)
        rp = reg.points
        if is_base:
            rp = scope_region_points(pd, [p for p in rp if not p.vehicle and not p.interior], scope) \
                if scope != "all" else rp
        pts += [p for p in rp if math.hypot(p.pos[0] - cx, p.pos[1] - cy) <= radius]
    return pts


def scenario_row(pd: PopData, p: pop.ScenarioPoint) -> list:
    """An area / tile file's ``scenarios`` row."""
    return [pd.name(p.type), round(p.pos[0], 2), round(p.pos[1], 2), round(p.pos[2], 2), round(p.heading, 3),
            p.time_start, p.time_end, p.probability, pd.name(p.model_set) if p.model_set else "", p.source,
            p.time_till_leaves]


def _quat_rotate(q, v):
    x, y, z, w = q
    vx, vy, vz = v
    # t = 2 q.xyz x v; v' = v + w t + q.xyz x t
    tx = 2 * (y * vz - z * vy)
    ty = 2 * (z * vx - x * vz)
    tz = 2 * (x * vy - y * vx)
    return (vx + w * tx + (y * tz - z * ty), vy + w * ty + (z * tx - x * tz), vz + w * tz + (x * ty - y * tx))


def _spawn_points(pd: PopData, cx, cy, radius) -> list[pop.ScenarioPoint]:
    """Archetype spawn points on the props placed around the area."""
    ents = np.load(cache_dir() / "gta5_ymap_entities.npy")
    act = json.loads((cache_dir() / "gta5_active_ymaps.json").read_text())
    active = np.array(sorted(int(x) for x in act.get("active", [])), dtype=np.int64)
    near = (np.hypot(ents["pos"][:, 0] - cx, ents["pos"][:, 1] - cy) <= radius) & np.isin(ents["ymap"], active)
    ents = ents[near]
    idx = AssetIndex.load_or_build()
    by_arch: dict[int, list] = {}
    ytyps = set()
    for h in set(int(x) for x in ents["archetype"]):
        a = idx.archetypes.get(h)
        if a:
            ytyps.add(tuple(a["ytyp"]))
    for loc in ytyps:
        r = pd.ac.read(loc)
        m = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
        for sp in pop.ytyp_spawn_points(m)[0]:
            by_arch.setdefault(sp.archetype, []).append(sp)
    out = []
    for e in ents:
        sps = by_arch.get(int(e["archetype"]))
        if not sps:
            continue
        q = tuple(float(x) for x in e["rot"])
        qe = (-q[0], -q[1], -q[2], q[3])  # stored inverted (FORMATS.md, "Entity rotation")
        yaw_e = 2 * math.atan2(qe[2], qe[3])
        for sp in sps:
            o = _quat_rotate(qe, sp.offset)
            sx, sy, sz, sw = sp.rotation
            yaw_s = 2 * math.atan2(sz, sw)
            out.append(pop.ScenarioPoint(sp.spawn_type, (float(e["pos"][0]) + o[0], float(e["pos"][1]) + o[1],
                                                        float(e["pos"][2]) + o[2]), yaw_e + yaw_s, sp.ped_type,
                                         sp.start, sp.end, int(sp.probability * 100) if sp.probability <= 1 else int(sp.probability),
                                         int(sp.time_till_leaves), sp.flags, source="prop"))
    return out


# ---------------------------------------------------------------------------
# export


def _ped_listing(listing: dict) -> list:
    return listing["pedmodels"]


def load_packed_ped(read, files, outfit: dict[int, tuple[int, int, int]] | None = None):
    """Ambient (component) peds: unlike the protagonists' per-component files,
    every drawable is in one ``<ped>.ydd`` (keyed by joaat of
    ``<comp>_<NNN>_<u|r|m>``) and every texture in one ``<ped>.ytd``
    (``<comp>_diff_<NNN>_<letter>_<race>``, plus the normal / spec maps the
    shaders name), next to ``<ped>.yft`` / ``<ped>.ymt`` in
    ``componentpeds_*.rpf``. Returns (Ped, texture dictionary)."""
    from .drawable import parse_ydd, parse_yft
    from .peds import PLACEHOLDER_MAX_VERTS, Ped, PedComponent, default_outfit, parse_ped_variation
    from .ytd import parse_ytd

    ped = files.name
    fr = parse_yft(read(files.get(f"{ped}.yft")))
    if fr.drawable is None or fr.drawable.skeleton is None:
        raise ValueError(f"{ped}.yft has no skeleton")
    ymt = read(files.get(f"{ped}.ymt"))
    var = parse_ped_variation(Pso(ymt) if isinstance(ymt, (bytes, bytearray)) else Meta(ymt.system, ymt.graphics))
    dd = parse_ydd(read(files.get(f"{ped}.ydd")))
    txd = parse_ytd(read(files.get(f"{ped}.ytd")))
    outfit = outfit if outfit is not None else default_outfit(var)
    comps, skipped = [], []
    for ci, (di, alt, ti) in sorted(outfit.items()):
        name = var.drawable_name(ci, di, alt)
        d = dd.get(name)
        if d is None:
            skipped.append(f"{name}: not in {ped}.ydd")
            continue
        nverts = sum(g.vertex_count for g in d.geometries("high"))
        if nverts <= PLACEHOLDER_MAX_VERTS:
            skipped.append(f"{name}: placeholder ({nverts} vertices)")
            continue
        tname = var.texture_name(ci, di, ti)
        comps.append(PedComponent(ci, di, ti, name, d, txd.get(tname), tname, files.get(f"{ped}.ydd")))
    return Ped(ped, fr.drawable.skeleton, var, comps, skipped), txd


def _random_outfit(var, rng: random.Random) -> dict[int, tuple[int, int, int]]:
    """A random ambient variation as the game assembles one: a drawable per
    component in slot order, each among those the YMT's compInfos allow next
    to the ones already chosen (``peds.restriction_fits``: the 10-18
    playtest's a_m_m_hillbilly_01 wore the overalls bib uppr_000 over the work
    trousers lowr_001 and had no midriff), and the race-specific textures in
    the head's race (texId) so face, arms and legs share one skin."""
    from .peds import restriction_fits

    out: dict[int, tuple[int, int, int]] = {}
    mask_inc = mask_exc = 0
    race = None
    for c, dvs in sorted(var.components.items()):  # head (0) first: it sets the race
        if not dvs:
            continue
        ok = [d for d in range(len(dvs)) if restriction_fits(*var.restrictions.get((c, d), (0, 0)), mask_inc, mask_exc)]
        d = rng.choice(ok or list(range(len(dvs))))
        inc, exc = var.restrictions.get((c, d), (0, 0))
        mask_inc |= inc
        mask_exc |= exc
        texs = dvs[d].textures
        idx = list(range(len(texs)))
        if race is not None:
            idx = [i for i in idx if texs[i][0] in (0, race)] or idx
        t = rng.choice(idx) if idx else 0
        if c == 0 and texs:
            race = texs[t][0]
        out[c] = (d, 0, t)
    return out


def audit_outfit(var, man: dict) -> list[str]:
    """Problems of one exported ambient outfit (its ped.json ``man``) against
    the model's variation data: a combination the game would not assemble
    (``peds.outfit_problems``) or a body component of the outfit that is not
    in the export (neither drawn nor a placeholder stub). [] = complete."""
    from .peds import default_outfit, outfit_problems

    outfit = {int(c): tuple(v) for c, v in (man.get("outfit") or {}).items()} or default_outfit(var)
    probs = outfit_problems(var, outfit)
    drawn = {c.get("drawable") for c in man.get("components", [])}
    stubs = {sk.split(":")[0] for sk in man.get("skipped", []) if "placeholder" in sk}
    for c, (d, alt, _t) in sorted(outfit.items()):
        if c in var.components and 0 <= d < len(var.components[c]):
            n = var.drawable_name(c, d, alt)
            if n not in drawn and n not in stubs:
                probs.append(f"{n}: not exported")
    return probs


def audit_outfits(root: Path, variation_of) -> dict[str, list[str]]:
    """Every exported ambient outfit under ``root`` (gamedata/population):
    ``peds/<model>/<k>/ped.json`` -> problems (``audit_outfit``);
    ``variation_of(model)`` -> PedVariation (None: model not found)."""
    out: dict[str, list[str]] = {}
    for f in sorted((Path(root) / "peds").glob("*/*/ped.json")):
        man = json.loads(f.read_text(encoding="utf-8"))
        model = man.get("model") or f.parent.parent.name
        var = variation_of(model)
        probs = ["no variation data"] if var is None else audit_outfit(var, man)
        if probs:
            out[f"{model}/{f.parent.name}"] = probs
    return out


# ---------------------------------------------------------------------------
# far ped LODs as one mesh


def ped_atlas_gltf(ped, embedded_lookup=None, lod: str = "low", cell: int = 128):
    """One drawable LOD of a dressed ped as ONE skinned primitive with ONE
    material (a diffuse atlas: each component texture scaled to ``cell`` px in
    a grid, UVs clamped to their cell), so a distant ambient ped is one draw
    call instead of 5-8. Normal / spec maps dropped (FITTED: unreadable at the
    med / low distances, 25 m+). Hidden hair layers are left out; all surfaces
    go through the cutout shader (hair cards keep their coverage).
    -> (glb bytes, manifest material dict, atlas RGBA, stats) or None."""
    from PIL import Image

    from .charexport import mat_to_y_up, material_for, quat_to_y_up, to_y_up, unique_bone_names
    from .export import geometry_arrays
    from .gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
    from .peds import COMPONENTS, SkinData, component_bone_map, copy_nearest_skin, is_cloth_shader, skin_geometry

    sk = ped.skeleton
    names = unique_bone_names(sk)
    g = GltfBuilder()
    g.doc["skins"] = []
    base = len(g.doc["nodes"])
    for b in sk.bones:
        node = {"name": names[len(g.doc["nodes"]) - base]}
        t = to_y_up(np.array(b.translation))
        q = quat_to_y_up(np.array(b.rotation))
        q = q / max(np.linalg.norm(q), 1e-12)
        s = np.array(b.scale, dtype=np.float64)
        s = np.where(np.isfinite(s) & (s != 0), s, 1.0)
        if np.any(np.abs(t) > 0):
            node["translation"] = [float(x) for x in t]
        if abs(q[3] - 1) > 1e-9:
            node["rotation"] = [float(x) for x in q]
        if np.any(np.abs(s - 1) > 1e-6):
            node["scale"] = [float(s[0]), float(s[2]), float(s[1])]
        g.node(node, root=False)
    roots = []
    for i, b in enumerate(sk.bones):
        pi = b.parent
        if 0 <= pi < len(sk.bones) and pi != i:
            g.doc["nodes"][base + pi].setdefault("children", []).append(base + i)
        else:
            roots.append(base + i)
    absm = [mat_to_y_up(a) for a in sk.absolute()]
    ibm = np.array([np.linalg.inv(a).T.reshape(-1) for a in absm], dtype=np.float32)
    bv = g.buffer_view(ibm.tobytes())
    g.doc["accessors"].append({"bufferView": bv, "componentType": 5126, "count": len(absm), "type": "MAT4"})
    g.doc["skins"].append({"name": ped.name, "joints": list(range(base, base + len(sk.bones))),
                           "inverseBindMatrices": len(g.doc["accessors"]) - 1, "skeleton": roots[0]})
    root = g.node({"name": ped.name, "children": roots})

    parts = []   # (arrays, joints, weights, texture key)
    texs: dict[str, np.ndarray] = {}
    for comp in ped.components:
        d = comp.drawable
        cname = COMPONENTS[comp.index]
        maps = component_bone_map(d, sk)
        k = 0
        geoms = []
        for dl, models in d.lods.items():
            for m in models:
                for geo in m.geometries:
                    if dl == lod and m.is_visible:
                        geoms.append((geo, maps[k]))
                    k += 1
        skins = [None if is_cloth_shader(d.shaders[geo.shader_index].name) else skin_geometry(d, geo, mp, sk)
                 for geo, mp in geoms]
        body_pos = [geo.positions for (geo, _), s in zip(geoms, skins) if s is not None]
        body_skin = [s for s in skins if s is not None]
        for (geo, _mp), sd in zip(geoms, skins):
            if geo.vertex_count == 0:
                continue
            sh = d.shaders[geo.shader_index]
            if material_for(sh, cname)["hidden"]:
                continue
            if sd is None:
                if not body_pos:
                    continue
                sd = copy_nearest_skin(geo.positions, np.concatenate(body_pos),
                                       SkinData(np.concatenate([s.joints for s in body_skin]),
                                                np.concatenate([s.weights for s in body_skin])))
            tn = sh.textures().get("DiffuseSampler")
            tex = comp.diffuse if comp.diffuse is not None else None
            if tex is None and tn and d.embedded_textures is not None:
                tex = d.embedded_textures.get(tn)
            if tex is None and tn and embedded_lookup is not None:
                tex = embedded_lookup(tn)
            key = tex.name.lower() if tex is not None else ""
            if tex is not None and key not in texs:
                texs[key] = tex.decode(0)
            parts.append((geometry_arrays(d, None, geo), sd, key, geo))
    if not parts:
        return None
    keys = sorted(texs)
    cols = max(1, math.ceil(math.sqrt(max(len(keys), 1))))
    rows = max(1, math.ceil(max(len(keys), 1) / cols))
    atlas = Image.new("RGBA", (cols * cell, rows * cell), (128, 128, 128, 255))
    for i, kk in enumerate(keys):
        im = Image.fromarray(np.ascontiguousarray(texs[kk])).convert("RGBA").resize((cell, cell), Image.LANCZOS)
        atlas.paste(im, ((i % cols) * cell, (i // cols) * cell))
    pos, nrm, jnt, wgt, uv, col, idx = [], [], [], [], [], [], []
    off = 0
    min_z = np.inf
    tris = 0
    # half a texel in from the cell edges so bilinear filtering stays inside
    pad = 0.5 / cell
    for arrs, sd, key, geo in parts:
        n = len(arrs["POSITION"])
        min_z = min(min_z, float(arrs["POSITION"][:, 2].min()))
        pos.append(to_y_up(arrs["POSITION"]).astype(np.float32))
        nrm.append(to_y_up(arrs["NORMAL"]).astype(np.float32) if "NORMAL" in arrs else np.tile([[0, 1, 0]], (n, 1)).astype(np.float32))
        jnt.append(sd.joints.astype(np.uint16))
        wgt.append(sd.weights.astype(np.float32))
        t = arrs.get("TEXCOORD_0")
        t = np.zeros((n, 2), np.float32) if t is None else np.clip(t.astype(np.float32), pad, 1.0 - pad)
        ci = keys.index(key) if key in texs else 0
        uv.append(np.stack([((ci % cols) + t[:, 0]) / cols, ((ci // cols) + t[:, 1]) / rows], axis=1).astype(np.float32))
        c = arrs.get("_COLOR0")
        if c is None:
            c = np.full((n, 4), 255, np.uint8)
        elif c.dtype != np.uint8:
            c = np.clip(c * 255 + 0.5, 0, 255).astype(np.uint8)
        col.append(c[:, :4] if c.shape[1] >= 4 else np.concatenate([c, np.full((n, 4 - c.shape[1]), 255, np.uint8)], axis=1))
        idx.append(geo.indices.astype(np.uint32) + off)
        off += n
        tris += geo.triangle_count
    ii = np.concatenate(idx)
    ii = ii.astype(np.uint16) if off <= 65535 else ii
    attrs = {"POSITION": g.accessor(np.concatenate(pos), minmax=True), "NORMAL": g.accessor(np.concatenate(nrm)),
             "JOINTS_0": g.accessor(np.concatenate(jnt)), "WEIGHTS_0": g.accessor(np.concatenate(wgt)),
             "TEXCOORD_0": g.accessor(np.concatenate(uv)), "COLOR_0": g.accessor(np.concatenate(col), normalized=True)}
    mi = g.material({"name": f"atlas_{lod}"})
    mesh = g.mesh(f"{ped.name}_{lod}_atlas", [{"attributes": attrs, "indices": g.accessor(ii, target=ELEMENT_ARRAY_BUFFER),
                                              "material": mi, "mode": 4}])
    mnode = g.node({"name": f"{lod}_atlas", "mesh": mesh, "skin": 0}, root=False)
    g.doc["nodes"][root].setdefault("children", []).append(mnode)
    mat = {"shader": "atlas", "mode": "cutout", "double_sided": True, "skin": False, "spec_intensity": 0.05,
           "spec_falloff": 20.0, "roughness": 0.8, "fresnel": 0.9, "bumpiness": 1.0, "spec_mask": [1.0, 0.0, 0.0],
           "order": 0.0, "hidden": False}
    return g.to_glb(), mat, np.asarray(atlas), {"vertices": off, "triangles": tris, "textures": len(keys)}


def export_peds(pd: PopData, models: list[str], out: Path, seed: int = 7,
                outfit_fn=None) -> tuple[dict, dict[int, str]]:
    """``outfit_fn(variation, k, rng)`` -> outfit k (None: the default variation) instead of the people's rule
    (outfit 0 the default, the rest random): the animals round's coverage of each drawable (gta5.animals)."""
    from .charexport import ped_to_gltf, unique_bone_names, write_json, write_png, write_texture_import
    from .peds import default_outfit, load_ped, outfit_problems, ped_files

    rng = random.Random(seed)
    info = {}
    tag_to_name: dict[int, str] = {}
    for m in models:
        pf = ped_files(_ped_listing(pd.listing), m, pd.dlc)
        if pf.get(f"{m}.yft") is None or pf.get(f"{m}.ymt") is None:
            print(f"  {m}: no model files")
            continue
        outfits = []
        packed = pf.get(f"{m}.ydd") is not None
        for k in range(OUTFITS):
            if packed:
                p0, txd = load_packed_ped(pd.ac.read, pf)
            else:
                p0, txd = load_ped(pd.ac.read, pf), None
            # outfit 0: the default variation, unless the YMT's inclusion sets rule it out (the game
            # dresses ambient peds at random; g_f_y_ballas_01's drawables 0 are not one set)
            if outfit_fn is not None:
                outfit = outfit_fn(p0.variation, k, rng)
            else:
                outfit = _random_outfit(p0.variation, rng) if k or outfit_problems(
                    p0.variation, default_outfit(p0.variation)) else None
            if outfit:
                p = load_packed_ped(pd.ac.read, pf, outfit)[0] if packed else load_ped(pd.ac.read, pf, outfit)
            else:
                p = p0
            ex = ped_to_gltf(p, embedded_lookup=txd.get if txd is not None else None)
            d = out / "peds" / m / str(k)
            d.mkdir(parents=True, exist_ok=True)
            (d / f"{m}.glb").write_bytes(ex.glb)
            for fn, img in ex.textures.items():
                write_png(d / "tex" / fn, img)
                write_texture_import(d / "tex" / fn)
            # the game's own lower LODs of the same components (med ~25 %, low ~5 % of
            # the vertices) for the distant peds, sharing the materials and textures
            ex.manifest["lod_files"] = {}
            for lod in ("med", "low"):
                el = ped_to_gltf(p, embedded_lookup=txd.get if txd is not None else None, lod=lod)
                if el.manifest["stats"]["vertices"] == 0:
                    continue
                (d / f"{m}_{lod}.glb").write_bytes(el.glb)
                ex.manifest["lod_files"][lod] = {"glb": f"{m}_{lod}.glb", "stats": el.manifest["stats"]}
                for k2, mat in el.manifest["materials"].items():
                    ex.manifest["materials"].setdefault(k2, mat)
                for fn, img in el.textures.items():
                    if fn not in ex.textures:
                        ex.textures[fn] = img
                        write_png(d / "tex" / fn, img)
                        write_texture_import(d / "tex" / fn)
                # the same LOD as one draw call (atlas): what the runtime shows
                at = ped_atlas_gltf(p, txd.get if txd is not None else None, lod, ATLAS_CELL[lod])
                if at is not None:
                    glb, amat, aimg, ast = at
                    (d / f"{m}_{lod}_atlas.glb").write_bytes(glb)
                    afn = f"atlas_{lod}.png"
                    write_png(d / "tex" / afn, aimg)
                    write_texture_import(d / "tex" / afn)
                    amat["diffuse"] = afn
                    ex.manifest["materials"][f"atlas_{lod}"] = amat
                    ex.manifest["lod_files"][lod]["atlas"] = {"glb": f"{m}_{lod}_atlas.glb", "stats": ast}
            # drawable LOD switch distances (rmcDrawable 0x70), the largest over the components
            ld = [0.0, 0.0, 0.0, 0.0]
            for c in p.components:
                for i, v in enumerate(getattr(c.drawable, "lod_dists", (0, 0, 0, 0))[:4]):
                    ld[i] = max(ld[i], float(v))
            ex.manifest["lod_dists"] = ld
            ex.manifest["model"] = m
            ex.manifest["outfit"] = {str(c): list(v) for c, v in (outfit or {}).items()}
            write_json(d / "ped.json", ex.manifest)
            for b, n in zip(p.skeleton.bones, unique_bone_names(p.skeleton)):
                tag_to_name.setdefault(b.tag, n)
            outfits.append({"dir": f"peds/{m}/{k}", "glb": f"{m}.glb", "stats": ex.manifest.get("stats"),
                            "components": [c["drawable"] for c in ex.manifest["components"]], "skipped": p.skipped})
            print(f"  {m}/{k}: {ex.manifest.get('stats')}, {len(ex.textures)} textures, glb {len(ex.glb) / 1e6:.1f} MB")
        pi = pd.peds.get(m)
        info[m] = {"outfits": outfits, "female": bool(pi and pd.name(pi.ped_type).lower() in ("civfemale", "female")
                                                     or m.split("_")[1].startswith("f")),
                   "movement_clip_set": pi.movement_clip_set if pi else 0}
    return info, tag_to_name


def export_clips(pd: PopData, wanted: dict[str, list[str]], tag_to_name: dict[int, str], out: Path,
                 loop: dict[str, bool]) -> dict:
    """wanted: dictionary name -> clip names (or '#<hash>'). Returns dict -> clip -> info."""
    from .charexport import clip_to_tres
    from .ycd import parse_ycd

    res: dict = {}
    for dname, clips in sorted(wanted.items()):
        y = pd.ycd.get(joaat(dname))
        if y is None:
            print(f"  missing clip dictionary {dname}")
            continue
        cd = parse_ycd(pd.ac.read(y[1]))
        for cn in clips:
            c = cd.clip(int(cn[1:])) if cn.startswith("#") else cd.clip(cn)
            if c is None:
                print(f"  {dname}: no clip {cn}")
                continue
            ce = clip_to_tres(c, tag_to_name, loop=loop.get(f"{dname}/{cn}", True))
            safe = re.sub(r"[^a-z0-9_]+", "_", (c.short_name or cn.lstrip("#")).lower())
            fn = out / "anims" / dname.replace("@", "_") / f"{safe}.tres"
            fn.parent.mkdir(parents=True, exist_ok=True)
            fn.write_text(ce.text)
            res.setdefault(dname, {})[cn] = {"file": str(fn.relative_to(out)).replace("\\", "/"), "length": ce.length,
                                             "tracks": ce.tracks, "mover_speed": ce.mover_speed}
    return res


def auto_models(pd: "PopData", vnames: dict[int, str], area: str) -> tuple[list[str], list[str]]:
    """The heaviest ped and car models of an area's schedule at 14:00 and 23:00 (a group's
    weight shared out over its models)."""
    cx, cy = AREAS[area]
    _z, sname = pd.schedule_for(cx, cy)
    if not sname or sname not in pd.schedules:
        return [], []
    pw: Counter = Counter()
    cw: Counter = Counter()
    for hour in (14, 23):
        sl = pd.schedules[sname].slot(hour)
        for g, w in sl.peds:
            ms = [pd.name(m).lower() for m in pd.groups.peds.get(joaat(g), [])]
            for m in ms:
                pw[m] += w / max(len(ms), 1)
        for g, w in sl.cars:
            ms = [vnames.get(m, "").lower() for m in pd.groups.vehicles.get(joaat(g), [])]
            ms = [m for m in ms if m and not m.startswith("0x")]
            for m in ms:
                cw[m] += w / max(len(ms), 1)
    peds = [m for m, _ in pw.most_common(AUTO_PEDS) if not m.startswith("0x")]
    cars = [m for m, _ in cw.most_common(AUTO_CARS)]
    return peds, cars


def export(areas: list[str], out: str | None = None, models: bool = True) -> None:
    from pop_listing import load_listing  # type: ignore

    from population import traffic_light_entities  # type: ignore

    t0 = time.time()
    root = Path(out) if out else OUT
    root.mkdir(parents=True, exist_ok=True)
    ac = ArchiveCache()
    listing = load_listing()
    pd = PopData(ac, listing)
    props = traffic_light_entities()
    vnames0 = _vehicle_names(ac)
    for an in areas:
        if an not in PED_MODELS:
            peds_auto, cars_auto = auto_models(pd, vnames0, an)
            PED_MODELS[an] = peds_auto
            for m in cars_auto:
                if m not in VEHICLE_MODELS:
                    VEHICLE_MODELS.append(m)
            print(f"{an}: models from its schedule: peds {peds_auto}, cars {cars_auto}")
    doc: dict = {"areas": {}, "schedules": {}, "ped_groups": {}, "car_groups": {}, "scenario_types": {}, "peds": {},
                 "clips": {}, "vehicles": VEHICLE_MODELS}
    sc_count: Counter = Counter()
    area_points: dict[str, list] = {}
    for an in areas:
        cx, cy = AREAS[an]
        roads, allnodes, idx = roads_for(ac, listing, cx, cy, RADIUS)
        lights = traffic_lights_for(roads, allnodes, idx, props)
        walk, n_kerb = drop_blocked_kerb(walk_for(ac, listing, cx, cy, RADIUS, allnodes), roads)
        print(f"{an}: {n_kerb} kerb walk nodes beside highways / in lanes left out")
        pts = _region_points(pd, cx, cy, RADIUS, scope=PEOPLE_BASE_SCOPE) + _spawn_points(pd, cx, cy, RADIUS)
        area_points[an] = pts
        for p in pts:
            if not p.vehicle:
                sc_count[p.type] += 1
        zones = []
        for z in pd.zones:
            if z.max[0] < cx - RADIUS or z.min[0] > cx + RADIUS or z.max[1] < cy - RADIUS or z.min[1] > cy + RADIUS:
                continue
            zb = pd.zonebind.get(z.id.lower())
            sname = pd.name(zb.sp_schedule) if zb else None
            zones.append({"id": z.id, "label": z.label, "min": list(z.min), "max": list(z.max), "schedule": sname})
            if sname and sname in pd.schedules:
                doc["schedules"][sname] = None
        _z, sched = pd.schedule_for(cx, cy)
        parked = parked_for(ac, cx, cy, RADIUS)
        a_doc = {"name": an, "center": [cx, cy], "radius": RADIUS, "schedule": sched, "zones": zones, "roads": roads,
                 "lights": lights, "walk": walk, "parked": parked}
        doc["areas"][an] = {"center": [cx, cy], "schedule": sched, "nodes": len(roads["nodes"]),
                            "links": len(roads["links"]), "lights": len(lights), "walk_nodes": len(walk["nodes"]),
                            "walk_edges": len(walk["edges"]), "crossings": len(walk["crossings"]),
                            "scenario_points": len(pts), "navmeshes": len(walk["meshes"]), "parked": len(parked),
                            "lamps": sum(len(L["lamps"]) for L in lights)}
        (root / "areas").mkdir(exist_ok=True)
        (root / "areas" / f"{an}.json").write_text(json.dumps(a_doc, separators=(",", ":")))
        print(f"{an}: schedule {sched}, {doc['areas'][an]} ({time.time() - t0:.0f} s)")
    # schedules and groups
    vnames = _vehicle_names(ac)
    for sname in list(doc["schedules"]):
        s = pd.schedules[sname]
        doc["schedules"][sname] = [{"max_peds": sl.max_peds, "max_scenario_peds": sl.max_scenario_peds,
                                    "max_cars": sl.max_cars, "max_parked": sl.max_parked, "peds": sl.peds, "cars": sl.cars}
                                   for sl in s.weekday]
        for sl in s.weekday:
            for g, _ in sl.peds:
                doc["ped_groups"][g] = [pd.name(m) for m in pd.groups.peds.get(joaat(g), [])]
            for g, _ in sl.cars:
                doc["car_groups"][g] = [vnames.get(m, f"0x{m:08X}") for m in pd.groups.vehicles.get(joaat(g), [])]

    # scenario types we animate: the most common ped scenario types of the areas with a base clip
    clips_wanted: dict[str, list[str]] = defaultdict(list)
    loop: dict[str, bool] = {}
    chosen = 0
    for h, n in sc_count.most_common():
        name = pd.name(h)
        si = pd.scenarios.get(name)
        if si is None or not si.anims or (chosen >= SCENARIO_TYPES_MAX and not name.startswith("WORLD_DOG_")):
            continue
        refs = {}
        for want_male in (True, False):
            for a in si.anims:
                if a.male not in (None, want_male) or not a.base:
                    continue
                r = pd.clip_of_set(a.base[0])
                if r:
                    refs["male" if want_male else "female"] = {"dict": r[0], "clip": f"#{r[1]}", "anim": a.name,
                                                                "prop": a.prop_set}
                    clips_wanted[r[0]].append(f"#{r[1]}")
                    break
        if refs:
            doc["scenario_types"][name] = {"count": n, "kind": si.kind, **refs}
            chosen += 1
    # scenario points (only supported types) into the area files
    for an in areas:
        p_ = root / "areas" / f"{an}.json"
        a_doc = json.loads(p_.read_text())
        a_doc["scenarios"] = [[pd.name(p.type), round(p.pos[0], 2), round(p.pos[1], 2), round(p.pos[2], 2),
                               round(p.heading, 3), p.time_start, p.time_end, p.probability, pd.name(p.model_set) if p.model_set else "",
                               p.source, p.time_till_leaves]
                              for p in area_points[an] if pd.name(p.type) in doc["scenario_types"] and not p.interior]
        doc["areas"][an]["scenario_points_animated"] = len(a_doc["scenarios"])
        for row in a_doc["scenarios"]:
            if row[8] and row[8] not in doc.setdefault("ped_model_sets", {}):
                doc["ped_model_sets"][row[8]] = [m.lower() for m, _w in pd.ped_sets.get(row[8], [])]
        p_.write_text(json.dumps(a_doc, separators=(",", ":")))
    if models:
        allm = sorted({m for an in areas for m in PED_MODELS.get(an, [])})
        info, tag_to_name = export_peds(pd, allm, root)
        doc["peds"] = info
        for m, inf in info.items():
            mcs = inf.get("movement_clip_set") or 0
            cs = pd.clipsets.get(mcs)
            y = pd.ycd.get(cs.dictionary) if cs else None
            r = (y[2], 0) if y else None
            dname = r[0] if r else ("move_f@generic" if inf["female"] else "move_m@generic")
            inf["movement"] = dname
            for cn in LOCO:
                clips_wanted[dname].append(cn)
            clips_wanted["move_f@generic" if inf["female"] else "move_m@generic"] += list(LOCO)
        clips_wanted[SHOVE_DICT] += list(SHOVE_CLIPS)
        clips_wanted[DRIVER_DICT] += [DRIVER_CLIP]
        for cn in SHOVE_CLIPS:
            loop[f"{SHOVE_DICT}/{cn}"] = False
        from .vehexport import export_models

        export_models(VEHICLE_MODELS)
        # each vehicle's driver clip from its seat layout (cars, the bus, bikes)
        doc["driver_seats"] = driver_seat_clips(ac, pd, VEHICLE_MODELS)
        for s in doc["driver_seats"].values():
            clips_wanted[s["dict"]].append(s["clip"])
        for k in clips_wanted:
            clips_wanted[k] = sorted(set(clips_wanted[k]))
        doc["clips"] = export_clips(pd, clips_wanted, tag_to_name, root, loop)
    if models:
        doc["props"] = export_props(pd, {r["prop"] for st in doc["scenario_types"].values() for g, r in st.items()
                                         if isinstance(r, dict) and r.get("prop")}, root)
    doc["car_palette"] = _PALETTE
    doc["ped_lod"] = ped_lod_distances(ac)
    (root / "population.json").write_text(json.dumps(doc, indent=1))
    print(f"done in {time.time() - t0:.0f} s -> {root}")


# ---------------------------------------------------------------------------
# island-wide tiles (stability round 2: peds and traffic everywhere, not only in the five areas)

TILE = 500.0          # m, square tiles on a world-aligned grid: tile (i, j) covers [i*TILE, (i+1)*TILE) x [j*TILE, ...)
TILE_MARGIN = 40.0    # m of overlap kept around a tile, so walk edges and lanes join across tile borders


def tile_name(i: int, j: int) -> str:
    return f"t{i}_{j}"


def tile_of(x: float, y: float) -> tuple[int, int]:
    return int(math.floor(x / TILE)), int(math.floor(y / TILE))


def _in_tile(x: float, y: float, x0: float, y0: float, m: float = TILE_MARGIN) -> bool:
    return x0 - m <= x < x0 + TILE + m and y0 - m <= y < y0 + TILE + m


def crop_roads(roads: dict, x0: float, y0: float) -> dict:
    """A tile's road nodes (with its margin) and the far ends of their links, re-indexed."""
    nodes = roads["nodes"]
    keep = {k for k, n in enumerate(nodes) if _in_tile(n[0], n[1], x0, y0)}
    for a, b, *_ in roads["links"]:
        if a in keep or b in keep:
            keep.add(a)
            keep.add(b)
    order = sorted(keep)
    re_ = {k: i for i, k in enumerate(order)}
    return {"nodes": [nodes[k] for k in order],
            "links": [[re_[ln[0]], re_[ln[1]], *ln[2:]] for ln in roads["links"] if ln[0] in re_ and ln[1] in re_],
            "node_keys": [roads["node_keys"][k] for k in order]}


def crop_walk(walk: dict, x0: float, y0: float) -> dict:
    """A tile's walk nodes (with its margin), their edges and crossings, re-indexed."""
    nodes = walk["nodes"]
    order = [k for k, n in enumerate(nodes) if _in_tile(n[0], n[1], x0, y0)]
    re_ = {k: i for i, k in enumerate(order)}
    return {"nodes": [nodes[k] for k in order],
            "edges": [[re_[a], re_[b]] for a, b in walk["edges"] if a in re_ and b in re_],
            "crossings": [[re_[a], re_[b], c] for a, b, c in walk["crossings"] if a in re_ and b in re_],
            "meshes": walk["meshes"]}


def export_tiles(out: str, base: str | None = None, only: tuple[float, float, float, float] | None = None,
                 log=print, scope: str = PEOPLE_BASE_SCOPE) -> dict:
    """The population data of the whole island as square tiles (``areas/t<i>_<j>.json``: an area's layout,
    plus stable traffic-light ids (YND area << 16 | node, as lamps.json) and the popzone boxes over the
    tile with their story schedules), and population.json extended with every schedule, ped / car group
    and scenario model set the tiles use (``tiles``: size, margin, the tile list).

    Models, clips and props stay the base export's (``base``: an existing gamedata/population, only
    read): scenario points keep to the types that already have clips; a zone's groups use the exported
    models (the runtime renormalises a slot over the models it has, as in the areas). ``only``: a GTA
    box (x0, y0, x1, y1) to export instead of the island. Written under ``out`` (a delta over
    gamedata/population: converter/godot/pack_dir.gd --src)."""
    from pop_listing import load_listing  # type: ignore

    from population import traffic_light_entities  # type: ignore

    t0 = time.time()
    root = Path(out)
    (root / "areas").mkdir(parents=True, exist_ok=True)
    doc = json.loads(((Path(base) if base else OUT) / "population.json").read_text())
    ac = ArchiveCache()
    listing = load_listing()
    pd = PopData(ac, listing)
    props = traffic_light_entities()
    vnames = _vehicle_names(ac)
    allnodes = _load_ynds(ac, listing, 0.0, 0.0, 8192.0 * 1.415)
    log(f"tiles: {len(allnodes)} path nodes ({time.time() - t0:.0f} s)")
    sc_types = set(doc.get("scenario_types", {}))
    pts_all = [p for p in _region_points(pd, 0.0, 0.0, 1e9, scope=scope) + _spawn_points(pd, 0.0, 0.0, 1e9)
               if not p.vehicle and not p.interior and pd.name(p.type) in sc_types]
    log(f"tiles: {len(pts_all)} scenario points of the {len(sc_types)} exported types ({time.time() - t0:.0f} s)")
    parked_all = parked_for(ac, 0.0, 0.0, 1e9)
    log(f"tiles: {len(parked_all)} car generators ({time.time() - t0:.0f} s)")
    # the island: the land zones' extent (the ocean boxes reach far out)
    land = []
    for z in pd.zones:
        zb = pd.zonebind.get(z.id.lower())
        if zb is None or pd.name(zb.sp_schedule) not in ("OCEAN", "NET_OCEAN"):
            land.append(z)
    xs0, ys0 = min(z.min[0] for z in land), min(z.min[1] for z in land)
    xs1, ys1 = max(z.max[0] for z in land), max(z.max[1] for z in land)
    if only:
        xs0, ys0, xs1, ys1 = only
    (i0, j0), (i1, j1) = tile_of(xs0, ys0), tile_of(xs1, ys1)
    mesh_cache: dict = {}
    tiles: dict = {}
    kerb_out = 0
    schedules: set = set()
    r = TILE / 2 * math.sqrt(2.0) + TILE_MARGIN * 1.5
    for i in range(i0, i1 + 1):
        # navmeshes of the columns left behind are dropped (the cache would hold the island)
        for k in [k for k, nm in mesh_cache.items() if float(nm.aabb_min[0]) + float(nm.aabb_size[0]) < i * TILE - TILE]:
            del mesh_cache[k]
        col = {k: n for k, n in allnodes.items() if abs(n.pos[0] - (i + 0.5) * TILE) < r + 300}
        for j in range(j0, j1 + 1):
            x0, y0 = i * TILE, j * TILE
            cx, cy = x0 + TILE / 2, y0 + TILE / 2
            sub = {k: n for k, n in col.items() if abs(n.pos[1] - cy) < r + 300}
            roads_r = roads_for(ac, listing, cx, cy, r, allnodes=sub)[0]
            roads = crop_roads(roads_r, x0, y0)
            # (the kerb rule against the whole radius' lanes, before the crop: a lane just outside the tile counts)
            walk_r, n_kerb = drop_blocked_kerb(walk_for(ac, listing, cx, cy, r, sub, mesh_cache), roads_r)
            kerb_out += n_kerb
            walk = crop_walk(walk_r, x0, y0)
            if not roads["nodes"] and not walk["nodes"]:
                continue
            lights = traffic_lights_for(roads, None, None, props)
            for L in lights:
                ka, kn = roads["node_keys"][L["junction"]]
                L["id"] = (int(ka) << 16) | int(kn)
            zones = []
            for z in pd.zones:
                if z.max[0] < x0 or z.min[0] > x0 + TILE or z.max[1] < y0 or z.min[1] > y0 + TILE:
                    continue
                zb = pd.zonebind.get(z.id.lower())
                sname = pd.name(zb.sp_schedule) if zb else None
                zones.append({"id": z.id, "label": z.label, "min": list(z.min), "max": list(z.max), "schedule": sname})
                if sname and sname in pd.schedules:
                    schedules.add(sname)
            _z, sched = pd.schedule_for(cx, cy)
            name = tile_name(i, j)
            sc = [scenario_row(pd, p) for p in pts_all if _in_tile(p.pos[0], p.pos[1], x0, y0, 0.0)]
            for row in sc:
                if row[8] and row[8] not in doc.setdefault("ped_model_sets", {}):
                    doc["ped_model_sets"][row[8]] = [m.lower() for m, _w in pd.ped_sets.get(row[8], [])]
            a_doc = {"name": name, "tile": [i, j], "center": [cx, cy], "radius": TILE / 2, "schedule": sched,
                     "zones": zones, "roads": roads, "lights": lights, "walk": walk,
                     "parked": [c for c in parked_all if _in_tile(c[0], c[1], x0, y0, 0.0)], "scenarios": sc}
            (root / "areas" / f"{name}.json").write_text(json.dumps(a_doc, separators=(",", ":")))
            tiles[name] = [i, j]
        log(f"tiles: column {i} ({i0}..{i1}), {len(tiles)} tiles, {kerb_out} kerb walk nodes left out ({time.time() - t0:.0f} s)")
    for sname in sorted(schedules):
        sch = pd.schedules[sname]
        doc["schedules"].setdefault(sname, [{"max_peds": sl.max_peds, "max_scenario_peds": sl.max_scenario_peds,
                                             "max_cars": sl.max_cars, "max_parked": sl.max_parked, "peds": sl.peds,
                                             "cars": sl.cars} for sl in sch.weekday])
        for sl in sch.weekday:
            for g, _ in sl.peds:
                doc["ped_groups"].setdefault(g, [pd.name(m) for m in pd.groups.peds.get(joaat(g), [])])
            for g, _ in sl.cars:
                doc["car_groups"].setdefault(g, [vnames.get(m, f"0x{m:08X}") for m in pd.groups.vehicles.get(joaat(g), [])])
    doc["tiles"] = {"size": TILE, "margin": TILE_MARGIN, "tiles": tiles}
    (root / "population.json").write_text(json.dumps(doc, indent=1))
    st = {"tiles": len(tiles), "schedules": len(doc["schedules"]), "seconds": round(time.time() - t0)}
    log(f"tiles: {st} -> {root}")
    return st


def add_scenario_rows(tile_doc: dict, rows: list[list]) -> int:
    """Appends ``rows`` to a tile's ``scenarios`` (its own rows kept first and unchanged), skipping a row whose type
    and position (dm, as PopData._scen_key) the tile already has. Returns the number added."""
    sc = tile_doc.setdefault("scenarios", [])
    have = {(r[0], round(r[1] * 10), round(r[2] * 10), round(r[3] * 10)) for r in sc}
    n = 0
    for r in rows:
        k = (r[0], round(r[1] * 10), round(r[2] * 10), round(r[3] * 10))
        if k in have:
            continue
        have.add(k)
        sc.append(r)
        n += 1
    return n


def add_model_sets(doc: dict, rows: list[list], sets: dict[str, list]) -> list[str]:
    """population.json ``ped_model_sets`` entries for the rows' sets it lacks (ambientpedmodelsets.meta's models);
    the names added."""
    pms = doc.setdefault("ped_model_sets", {})
    added = []
    for r in rows:
        if r[8] and r[8] not in pms:
            pms[r[8]] = [m.lower() for m, _w in sets.get(r[8], [])]
            added.append(r[8])
    return added


def export_scenario_delta(tiles: str, out: str, scope: str = PEOPLE_BASE_SCOPE, log=print) -> dict:
    """Countryside scenario peds (10-31): the base-only regions' people points (``scope``) added to the existing
    island tiles (``tiles``: a ``population.py tiles`` output, only read) without rebuilding them: each tile that gains
    points is written whole to ``out/areas`` with its own rows first and unchanged and the new ones after; every other
    field is the tile's own. ``out/population.json`` when model sets are added (else not written). Points in a square
    with no tile (no roads, no walk network: the export leaves such squares out) are counted, not added."""
    from pop_listing import load_listing  # type: ignore

    t0 = time.time()
    src, root = Path(tiles), Path(out)
    (root / "areas").mkdir(parents=True, exist_ok=True)
    doc = json.loads((src / "population.json").read_text())
    sc_types = set(doc.get("scenario_types", {}))
    have_tiles = doc.get("tiles", {}).get("tiles", {})
    ac = ArchiveCache()
    listing = load_listing()
    pd = PopData(ac, listing)
    pts = [p for p in _region_points(pd, 0.0, 0.0, 1e9, scope=scope, base_only=True)
           if not p.vehicle and not p.interior]
    unsupported = Counter(pd.name(p.type) for p in pts if pd.name(p.type) not in sc_types)
    pts = [p for p in pts if pd.name(p.type) in sc_types]
    by_tile: dict[str, list] = defaultdict(list)
    for p in pts:
        by_tile[tile_name(*tile_of(p.pos[0], p.pos[1]))].append(scenario_row(pd, p))
    st = {"scope": scope, "points": len(pts), "tiles_changed": 0, "rows_added": 0, "no_tile": 0, "no_tile_squares": 0,
          "types": Counter(), "unsupported": dict(unsupported.most_common())}
    all_rows = []
    for name in sorted(by_tile):
        rows = by_tile[name]
        if name not in have_tiles:
            st["no_tile"] += len(rows)
            st["no_tile_squares"] += 1
            continue
        a_doc = json.loads((src / "areas" / f"{name}.json").read_text())
        n = add_scenario_rows(a_doc, rows)
        if not n:
            continue
        (root / "areas" / f"{name}.json").write_text(json.dumps(a_doc, separators=(",", ":")))
        st["tiles_changed"] += 1
        st["rows_added"] += n
        all_rows += a_doc["scenarios"][-n:]
    for r in all_rows:
        st["types"][r[0]] += 1
    st["model_sets_added"] = add_model_sets(doc, all_rows, pd.ped_sets)
    if st["model_sets_added"]:
        (root / "population.json").write_text(json.dumps(doc, indent=1))
    st["types"] = dict(st["types"].most_common())
    st["seconds"] = round(time.time() - t0)
    # (beside the output, not in it: the output is packed as it is)
    root.with_name(root.name + "_report.json").write_text(json.dumps(st, indent=1))
    log(f"scenario delta: {len(pts)} points of the {len(sc_types)} exported types, {st['rows_added']} rows in "
        f"{st['tiles_changed']} tiles, {st['no_tile']} in {st['no_tile_squares']} squares with no tile, model sets "
        f"added {len(st['model_sets_added'])} ({st['seconds']} s) -> {root}")
    return st


def export_props(pd: PopData, prop_sets: set[str], out: Path) -> dict:
    """Hand props of the animated scenarios: propsets.meta (CAmbientModelSets)
    prop set -> first model -> its drawable as props/<model>.glb (textures
    embedded; export_gltf's resolver: archetype -> YDD / YDR / YFT, texture
    dictionary chain). Attached to the ped's PH_R_Hand bone at runtime."""
    import sys as _sys

    from export_gltf import Resolver  # type: ignore

    from .export import drawable_to_gltf

    sets = pop.parse_model_sets(pd.ac.read(("update/update.rpf", "common/data/ai/propsets.meta")).decode("utf-8", "replace"))
    res = Resolver()
    outp = {}
    for ps in sorted(prop_sets):
        models = sets.get(ps, [])
        if not models:
            print(f"  prop set {ps}: not in propsets.meta")
            continue
        name = models[0][0].lower()
        try:
            d, arch, notes = res.drawable(name)
            g, rep = drawable_to_gltf(d, res.texture_lookup(d, arch, notes), lod="high", name=name)
        except Exception as ex:  # noqa: BLE001
            print(f"  prop {name}: {type(ex).__name__}: {ex}", file=_sys.stderr)
            continue
        fn = out / "props" / f"{name}.glb"
        fn.parent.mkdir(parents=True, exist_ok=True)
        fn.write_bytes(g.to_glb())
        outp[ps] = {"model": name, "glb": f"props/{name}.glb", "triangles": rep.triangles,
                    "missing_textures": rep.textures_missing}
        print(f"  prop {ps}: {name} {rep.triangles} triangles, missing {rep.textures_missing}")
    return outp


def ped_lod_distances(ac: ArchiveCache) -> dict:
    """visualsettings.dat "Lod distances for peds": ped.lod.distance.high /
    medium / low and pedincar.lod.distance.high(.x64)."""
    out = {}
    for loc in (("update/update.rpf", "common/data/visualsettings.dat"), ("common.rpf", "data/visualsettings.dat")):
        try:
            text = ac.read(loc).decode("utf-8", "replace")
        except FileNotFoundError:
            continue
        for line in text.splitlines():
            p = line.split("#", 1)[0].split()
            if len(p) == 2 and (p[0].startswith("ped.lod.distance.") or p[0].startswith("pedincar.lod.distance.")):
                out[p[0]] = float(p[1])
        break
    return out


_PALETTE: list = []


def _vehicle_names(ac: ArchiveCache) -> dict[int, str]:
    """Vehicle model names by hash; also fills _PALETTE (carcols colour index ->
    sRGB, for the per-spawn paint of the carvariations colour combinations)."""
    out = {}
    try:
        from vehicles import build_database  # type: ignore
        from vehicles_listing import load_listing as vl  # type: ignore

        db, _ = build_database(ac, vl())
        for m in db.vehicles:
            out[joaat(m)] = m.lower()
        _PALETTE[:] = [list(c.rgb) if c.rgb else None for c in db.colours]
    except Exception as ex:  # noqa: BLE001
        print("vehicle names:", ex)
    return out
