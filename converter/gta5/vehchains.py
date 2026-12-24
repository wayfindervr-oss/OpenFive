"""Ambient boats and aircraft: the vehicle scenario chains of the scenario regions.

GTA V's ambient planes, helicopters and boats are scenario vehicles: a vehicle scenario point
(``WORLD_VEHICLE_DRIVE_SOLO``, ``WORLD_VEHICLE_DRIVE_PASSENGERS``, ``WORLD_VEHICLE_HELI_LIFEGUARD``, ``DRIVE``...)
names a vehicle model set (``VehicleModelSetNames`` -> ``common/data/ai/vehiclemodelsets.meta``: AIRPORT_PLANES
= jet, JETSKI = seashark, POLICE_HELI = buzzard2 / polmav...), and the region's ``ChainingGraph`` links the points
into routes: ``Nodes`` (Position, ScenarioType, HasIncomingEdges / HasOutgoingEdges), ``Edges`` (NodeIndexFrom,
NodeIndexTo, Action, NavMode, NavSpeed) and ``Chains`` (EdgeIds). The flight routes are ``ng_planes*.ymt`` (sky
chains at 700-1,900 m and the airport approaches); the boats' are the coast regions (vespucci_beach, paleto_bay,
south_vespucci, the reservoir...). Layout as CodeWalker's public ``ScenarioRegion`` / ``MCScenarioChainingGraph``
(MIT) reads it; checked on the install (64,940 chaining nodes, 58,312 edges).

``NavSpeed`` is CodeWalker's ``CScenarioChainingEdge__eNavSpeed`` enum: 5, 10, 15, 25, 35, 45, 55, 65, 80, 100, 125,
150, 200 mph (0-12), then walk / run / sprint (13-15). The planes' sky edges are 10-12 (125-200 mph), their landing
approaches step down 9 -> 6 (100 -> 55 mph).

Output (``vehicles.py chains`` -> ``gamedata/vehicles/ambient_chains.json``, derived from the player's files: gitignored):

    {"sets": {set: [model, ...]},
     "graphs": [{"region": file, "nodes": [[x, y, z, point], ...], "edges": [[from, to, speed m/s, nav mode], ...]}],
     "points": [{"type", "set", "start", "end", "prob", "mp_sp"}]}

GTA coordinates (the runtime converts). ``point`` is the index into ``points`` of the vehicle scenario point at the
node (within 0.5 m), -1 when there is none. Only graphs whose points use a boat / plane / heli set are kept.
"""

from __future__ import annotations

import json
import math
import re
from dataclasses import dataclass
from pathlib import Path

from . import population as pop
from .assets import ArchiveCache
from .hashes import joaat
from .meta import Meta, Pso

MPH = 0.44704
NAV_SPEED_MPH = [5, 10, 15, 25, 35, 45, 55, 65, 80, 100, 125, 150, 200]
NAV_SPEED_OTHER = {13: 1.5, 14: 4.0, 15: 6.0}  # walk / run / sprint (m/s, INFERRED: the peds' gaits)

## the vehicle model sets of boats / aircraft (vehiclemodelsets.meta names); the runtime checks each model's type
AIR_SEA_SETS = re.compile(r"(PLANE|HELI|BOAT|JETSKI|JET\b)", re.I)


def nav_speed(i: int) -> float:
    if 0 <= i < len(NAV_SPEED_MPH):
        return NAV_SPEED_MPH[i] * MPH
    return NAV_SPEED_OTHER.get(i, 10.0)


def parse_model_sets(text: str) -> dict[str, list[str]]:
    """vehiclemodelsets.meta: CAmbientModelSet Name -> its Models' names (lower case)."""
    out: dict[str, list[str]] = {}
    for m in re.finditer(r'<Item type="CAmbientModelSet">\s*<Name>([^<]+)</Name>\s*<Models>(.*?)</Models>', text, re.S):
        out[m.group(1).strip()] = [n.strip().lower() for n in re.findall(r"<Name>([^<]+)</Name>", m.group(2))]
    return out


@dataclass
class ChainGraph:
    region: str
    nodes: list[list]
    edges: list[list]


def region_graph(c: Meta | Pso, region: str, names: dict[int, str], vehicle_types: set[int],
                 points_out: list[dict], set_ok) -> ChainGraph | None:
    """The chaining graph of one region with its vehicle points; None when no node is an air / sea vehicle point."""
    root = c.root()
    reg = pop.parse_scenario_region(c, vehicle_types)
    cg = root.get("ChainingGraph")
    if cg is None:
        return None
    nodes = pop._arr(c, cg.get("Nodes"))
    edges = pop._arr(c, cg.get("Edges"))
    if not nodes or not edges:
        return None
    vpts = [p for p in reg.points if p.vehicle]
    grid: dict[tuple[int, int], list] = {}
    for p in vpts:
        grid.setdefault((int(p.pos[0] // 4), int(p.pos[1] // 4)), []).append(p)
    out_nodes: list[list] = []
    keep = False
    for n in nodes:
        x, y, z = (float(v) for v in n.values["Position"][:3])
        best = None
        for gx in (-1, 0, 1):
            for gy in (-1, 0, 1):
                for p in grid.get((int(x // 4) + gx, int(y // 4) + gy), []):
                    d = math.dist((x, y, z), p.pos)
                    if d < 0.5 and (best is None or d < best[0]):
                        best = (d, p)
        pi = -1
        if best is not None:
            p = best[1]
            sname = names.get(p.model_set, "")
            if set_ok(sname):
                keep = True
                pi = len(points_out)
                points_out.append({"type": names.get(p.type, f"0x{p.type:08X}"), "set": sname, "start": p.time_start,
                                   "end": p.time_end, "prob": p.probability, "mp_sp": p.available_mp_sp})
        out_nodes.append([round(x, 2), round(y, 2), round(z, 2), pi])
    if not keep:
        return None
    raw = []
    for e in edges:
        v = e.values
        raw.append([int(v["NodeIndexFrom"]), int(v["NodeIndexTo"]), round(nav_speed(int(v.get("NavSpeed", 0))), 2),
                    int(v.get("NavMode", 0))])
    return ChainGraph(region, *prune(out_nodes, raw))


## Boats round 2 (11-05): the static boat points (no chain: moored / idle boats). WORLD_VEHICLE_BOAT_IDLE /
## _ALAMO / _MARQUIS (scenarios.meta: NoIncomingLinks NoOutgoingLinks OnlyUseIdleVehicleSeats, their Models a ped
## set: BEACH / SALTON, the peds idling aboard) and the empty / parked vehicle types with a boat set (WORLD_VEHICLE_EMPTY
## JETSKI at the Country Club's jetty, LIFEGUARD_JETSKI on Del Perro beach, BOATS_SALTON on the Alamo Sea shore ...).
IDLE_TYPES = re.compile(r"^WORLD_VEHICLE_(BOAT_IDLE\w*|EMPTY|PARK_\w+)$")
## a BOAT_IDLE point with no model set (chumash.ymt's three): INFERRED, the idle boats' own set
IDLE_DEFAULT_SET = "BOATS_IDLE"


def idle_points(c: Meta | Pso, region: str, names: dict[int, str], vehicle_types: set[int], set_ok,
                known: dict | None = None) -> list[dict]:
    """The region's static boat points: {"pos": [x, y, z] (GTA), "heading" (rad, GTA: 0 = +Y, counter-clockwise),
    "type", "set", "start", "end", "prob", "mp_sp", "region"}."""
    reg = pop.parse_scenario_region(c, vehicle_types)
    known = known or {}
    out = []
    for p in reg.points:
        if not p.vehicle:
            continue
        t = names.get(p.type, "")
        if not IDLE_TYPES.match(t):
            continue
        s = names.get(p.model_set, "") if p.model_set else ""
        if not s and "BOAT_IDLE" in t:
            s = IDLE_DEFAULT_SET
        # (a BOAT_IDLE point's own set need not read as a boat's: WORLD_VEHICLE_BOAT_IDLE_MARQUIS names MARQUIS)
        if not (set_ok(s) or ("BOAT_IDLE" in t and set_ok(IDLE_DEFAULT_SET) and s in known)):
            continue
        out.append({"pos": [round(float(v), 2) for v in p.pos], "heading": round(float(p.heading), 3), "type": t, "set": s,
                    "start": p.time_start, "end": p.time_end, "prob": p.probability, "mp_sp": p.available_mp_sp,
                    "region": region})
    return out


def prune(nodes: list[list], edges: list[list]) -> tuple[list[list], list[list]]:
    """Only the routes of the air / sea points: the nodes connected (either way) to a node with a point (n[3] >= 0)."""
    adj: dict[int, list[int]] = {}
    for a, b, _s, _m in edges:
        adj.setdefault(a, []).append(b)
        adj.setdefault(b, []).append(a)
    seen = {i for i, n in enumerate(nodes) if n[3] >= 0}
    todo = list(seen)
    while todo:
        i = todo.pop()
        for j in adj.get(i, []):
            if j not in seen:
                seen.add(j)
                todo.append(j)
    order = sorted(seen)
    remap = {old: new for new, old in enumerate(order)}
    return [nodes[i] for i in order], [[remap[a], remap[b], s, m] for a, b, s, m in edges if a in remap and b in remap]


def export_chains(out: Path, log=print) -> dict:
    from pop_listing import load_listing  # type: ignore

    from .popexport import PopData

    ac = ArchiveCache()
    listing = load_listing()
    pd = PopData(ac, listing)
    vms = ac.read(("update/update.rpf", "common/data/ai/vehiclemodelsets.meta")).decode("utf-8", "replace")
    sets = parse_model_sets(vms)
    names = dict(pd.names)
    for n in sets:
        names[joaat(n)] = n
    # the region files: the update's copy over the base one, by file name; story-mode level only (not the
    # prologue's North Yankton)
    files: dict[str, tuple[str, str]] = {}
    for a, e, _v, _s in listing["meta"]:
        el = e.lower()
        if "/scenario/" not in el or not el.endswith(".ymt") or "levels/gta5/" not in el or "dlcpacks" in a.lower():
            continue
        fn = el.rsplit("/", 1)[-1]
        if fn in ("sp_manifest.ymt", "prologue.ymt"):
            continue
        if fn not in files or a.startswith("update/update.rpf"):
            files[fn] = (a, e)
    points: list[dict] = []
    graphs = []
    idle: list[dict] = []

    def set_ok(s: str) -> bool:
        return bool(s) and bool(AIR_SEA_SETS.search(s)) and s in sets

    for fn in sorted(files):
        r = ac.read(files[fn])
        c = Pso(r) if isinstance(r, (bytes, bytearray)) else Meta(r.system, r.graphics)
        try:
            g = region_graph(c, fn, names, pd.scenario_vehicle_types, points, set_ok)
        except (ValueError, KeyError) as ex:
            log(f"chains: {fn}: {ex}")
            continue
        if g is not None:
            graphs.append({"region": fn, "nodes": g.nodes, "edges": g.edges})
        try:
            idle += idle_points(c, fn, names, pd.scenario_vehicle_types, set_ok, sets)
        except (ValueError, KeyError) as ex:
            log(f"chains: idle {fn}: {ex}")
    used = sorted({p["set"] for p in points} | {p["set"] for p in idle})
    doc = {"sets": {s: sets[s] for s in used}, "graphs": graphs, "points": points, "idle": idle}
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, separators=(",", ":")))
    ac.close()
    rep = {"regions": len(graphs), "nodes": sum(len(g["nodes"]) for g in graphs),
           "edges": sum(len(g["edges"]) for g in graphs), "points": len(points), "sets": {s: sets[s] for s in used}}
    rep["idle"] = len(idle)
    log(f"chains: {rep['regions']} regions, {rep['nodes']} nodes, {rep['edges']} edges, {rep['points']} air / sea points -> {out}")
    return rep
