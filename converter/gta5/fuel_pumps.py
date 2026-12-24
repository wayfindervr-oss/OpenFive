"""The map's petrol pumps, for the optional Realism: Fuel mode (user-approved 2026-10-20; FORMATS.md
"Optional modes (not 1:1)"): every placement of a pump archetype in the story-mode map index
(``_tools/cache/gta5_ymap_entities.npy``, the active ymaps of ``gta5_active_ymaps.json``), written as
``fuel_pumps.json`` next to the population data.

    {"pumps": [[x, y, z, heading_deg, "archetype"], ...], "stations": [[x, y, z, pumps], ...]}

GTA coordinates (z up); heading = the placement's yaw (the stored quaternion is inverted: FORMATS.md
"Entity rotation"), degrees counter-clockwise from +Y as the game's headings. Stations are the pumps
grouped within ``STATION_RADIUS`` (their centroid): only a summary for the logs and the tests.
Only positions and archetype names leave the install: no model or text data.
"""
from __future__ import annotations

import json
import math
from pathlib import Path

from .hashes import joaat

## The pump props (the game's gas station pumps; names as the map's archetypes)
PUMP_ARCHETYPES: tuple[str, ...] = (
    "prop_gas_pump_1a", "prop_gas_pump_1b", "prop_gas_pump_1c", "prop_gas_pump_1d",
    "prop_gas_pump_old2", "prop_gas_pump_old3", "prop_vintage_pump",
)
STATION_RADIUS = 40.0


def pump_hashes() -> dict[int, str]:
    return {joaat(n) & 0xFFFFFFFF: n for n in PUMP_ARCHETYPES}


def yaw_of(rot) -> float:
    """Heading in degrees of a placement's stored (inverted) quaternion (x, y, z, w)."""
    qx, qy, qz, qw = (float(v) for v in rot)
    ex, ey, ez, ew = -qx, -qy, -qz, qw
    # yaw about +Z of the rotation (x, y, z, w)
    return math.degrees(math.atan2(2.0 * (ew * ez + ex * ey), 1.0 - 2.0 * (ey * ey + ez * ez)))


def pumps_from(ents, active: set[int] | None) -> list[list]:
    """[[x, y, z, heading, archetype]] of the pump placements in an entity array (fields archetype,
    ymap, pos, rot), one per spot (duplicates across ymaps dropped)."""
    want = pump_hashes()
    out: list[list] = []
    seen: set[tuple] = set()
    for e in ents:
        a = int(e["archetype"]) & 0xFFFFFFFF
        if a not in want:
            continue
        if active is not None and int(e["ymap"]) not in active:
            continue
        p = [float(x) for x in e["pos"]]
        key = (a, round(p[0], 1), round(p[1], 1))
        if key in seen:
            continue
        seen.add(key)
        out.append([round(p[0], 3), round(p[1], 3), round(p[2], 3), round(yaw_of(e["rot"]), 2), want[a]])
    out.sort(key=lambda r: (r[0], r[1]))
    return out


def stations_of(pumps: list[list], radius: float = STATION_RADIUS) -> list[list]:
    """Pumps grouped by proximity (single linkage within `radius`): [[cx, cy, cz, count]]."""
    groups: list[list[int]] = []
    for i, p in enumerate(pumps):
        hit = [g for g in groups if any(math.hypot(p[0] - pumps[j][0], p[1] - pumps[j][1]) < radius for j in g)]
        merged = [i]
        for g in hit:
            merged += g
            groups.remove(g)
        groups.append(merged)
    out = []
    for g in groups:
        n = len(g)
        out.append([round(sum(pumps[j][0] for j in g) / n, 2), round(sum(pumps[j][1] for j in g) / n, 2),
                    round(sum(pumps[j][2] for j in g) / n, 2), n])
    out.sort(key=lambda r: (r[0], r[1]))
    return out


def export_pumps(out_dir: Path, cache: Path) -> dict:
    import numpy as np

    ents = np.load(cache / "gta5_ymap_entities.npy")
    active = None
    ap = cache / "gta5_active_ymaps.json"
    if ap.is_file():
        act = json.loads(ap.read_text())
        active = {int(n) for n in (act.get("active", []) if isinstance(act, dict) else act)}
    sel = np.isin(ents["archetype"].astype(np.uint32), np.array(list(pump_hashes()), dtype=np.uint32))
    pumps = pumps_from(ents[sel], active)
    stations = stations_of(pumps)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "fuel_pumps.json").write_text(json.dumps({"pumps": pumps, "stations": stations}, separators=(",", ":")))
    by: dict[str, int] = {}
    for p in pumps:
        by[p[4]] = by.get(p[4], 0) + 1
    return {"pumps": len(pumps), "stations": len(stations), "by_archetype": by}
