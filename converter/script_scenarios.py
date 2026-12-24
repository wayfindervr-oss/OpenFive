"""Every scenario point of the story map for the scripts' scenario queries (missions round 28).

    _tools\\py\\Scripts\\python.exe converter\\script_scenarios.py [--out gamedata/population/script_scenarios]

The population tiles carry only the scenario points of the types the ambient peds can play (popexport: the supported
types), so a mission's guard post on a type the ambient set leaves out (jewelry_prep1a's WORLD_HUMAN_SECURITY_SHINE_TORCH
at the Bugstars depot) did not exist for DOES_SCENARIO_(OF_TYPE_)EXIST_IN_AREA. This writes every story region's points
(base and update regions, the update's copy winning: popexport._region_points, scope "all"), interior and vehicle
points included, as tiles of TILE m: ``<out>/t<i>_<j>.json`` = ``{"points": [[type name, x, y, z], ...]}`` (GTA
coordinates, 2 decimals) and ``<out>/index.json`` = ``{"tile": TILE, "tiles": [names]}``. Read from the player's
install through the key cache; derived data, gitignored with gamedata.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "population" / "script_scenarios"
TILE = 500.0


def tile_name(x: float, y: float, tile: float = TILE) -> str:
    return f"t{int(math.floor(x / tile))}_{int(math.floor(y / tile))}"


def tiles_of(rows: list[list], tile: float = TILE) -> dict[str, list[list]]:
    """[type, x, y, z] rows grouped by the tile their (x, y) falls in."""
    out: dict[str, list[list]] = defaultdict(list)
    for r in rows:
        out[tile_name(float(r[1]), float(r[2]), tile)].append(r)
    return out


def write(out: Path, rows: list[list], tile: float = TILE) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    by = tiles_of(rows, tile)
    for name, rs in by.items():
        (out / f"{name}.json").write_text(json.dumps({"points": rs}, separators=(",", ":")))
    idx = {"tile": tile, "tiles": sorted(by)}
    (out / "index.json").write_text(json.dumps(idx, separators=(",", ":")))
    return {"points": len(rows), "tiles": len(by)}


def build(out: Path = OUT, log=print) -> dict:
    from pop_listing import load_listing  # type: ignore
    from gta5.assets import ArchiveCache
    from gta5.popexport import PopData, _region_points
    ac = ArchiveCache()
    pd = PopData(ac, load_listing())
    pts = _region_points(pd, 0.0, 0.0, 1e9, include_base=True, scope="all")
    rows = [[pd.name(p.type), round(p.pos[0], 2), round(p.pos[1], 2), round(p.pos[2], 2)] for p in pts if p.type]
    ac.close()
    rep = write(out, rows)
    log(f"script scenarios: {rep['points']} points in {rep['tiles']} tiles -> {out}")
    return rep


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=OUT)
    a = ap.parse_args()
    build(a.out if a.out.is_absolute() else REPO_ROOT / a.out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
