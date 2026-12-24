"""Boats round 2 (11-05): each boat's walkable deck, from its own fragment bound composite.

GTA V boats carry a bound composite (``fragType`` -> physics LOD -> archetype -> bound; ``fragphys``) whose first
children are the hull twice: a BVH geometry (type 8) and a geometry (type 4) with the same vertices (Jetmax 86 / 86,
Dinghy 95 / 79, Squalo 132 / 132). The BVH is the concave one: its triangles step down into the cockpit (the Jetmax's
gunwales at z 0.65-0.73, the cockpit floor at -0.08, the stern well at -0.05; ``deck_probe`` height maps), so a ped can
stand inside the boat; the rest are the windscreen, rails, seats (capsules) and one large box per boat. The Seashark
has no BVH: its seven small geometry pieces are the shape.

The deck = the BVH children's triangles (else every geometry child's), Godot axes (x, z, -y), the model frame (the
composite's children are placed in the fragment's frame, which is the drawable's: the hull's box matches the model
bbox to the cm on the boats checked). Box polygons become 12 triangles; capsules / spheres / boxes (the seat proxies,
the big hull boxes) are left out: they are not floors.

``python -m gta5.boatdecks [model ...]`` (default: the exported vehicles whose vehicle.json type is
VEHICLE_TYPE_BOAT) writes ``gamedata/physics/boat_decks.json``: ``{"models": {model: {"tris": [x, y, z, ...] (9 floats
a triangle, mm), "source": "bvh" / "geometry", "children": [...]}}}``. Read by scripts/vehicles/boat_deck.gd.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import numpy as np

from .fragphys import composite_children, frag_bound, geometry_triangles
from .rsc7 import ResourceReader

REPO_ROOT = Path(__file__).resolve().parents[2]


def deck_triangles(rr: ResourceReader) -> tuple[np.ndarray, str, list[int]]:
    """The deck triangles (n, 3, 3), GTA axes, model frame; the source kind; the children used."""
    b = frag_bound(rr)
    if not b:
        return np.zeros((0, 3, 3), np.float32), "", []
    kids = composite_children(rr, b)
    bvh = [i for i, k in enumerate(kids) if k[1] == 8]
    use = bvh if bvh else [i for i, k in enumerate(kids) if k[1] == 4]
    parts = [geometry_triangles(rr, kids[i][0], kids[i][2]) for i in use]
    parts = [p for p in parts if len(p)]
    tris = np.concatenate(parts) if parts else np.zeros((0, 3, 3), np.float32)
    return tris, ("bvh" if bvh else "geometry"), use


def to_godot(tris: np.ndarray) -> np.ndarray:
    """GTA (x right, y forward, z up) -> Godot (x, z, -y); the winding kept (both faces collide at runtime)."""
    t = np.asarray(tris, np.float64)
    return np.stack([t[..., 0], t[..., 2], -t[..., 1]], -1)


def deck_doc(tris_godot: np.ndarray, source: str, children: list[int]) -> dict:
    return {"tris": [round(float(x), 3) for x in tris_godot.reshape(-1)], "source": source, "children": children}


def main(argv: list[str]) -> int:
    from .paths import cache_dir
    os.environ.setdefault("QUESTCITY_CACHE", str(cache_dir()))
    from .assets import ArchiveCache

    vdir = REPO_ROOT / "gamedata" / "vehicles"
    models = argv or sorted(p.name for p in vdir.iterdir() if (p / "vehicle.json").is_file()
                            and json.loads((p / "vehicle.json").read_text()).get("type") == "VEHICLE_TYPE_BOAT")
    ac = ArchiveCache()
    out: dict[str, dict] = {}
    for m in models:
        vj = vdir / m / "vehicle.json"
        if not vj.is_file():
            print(f"  {m}: not exported")
            continue
        src = json.loads(vj.read_text()).get("source")
        if not src:
            continue
        rr = ResourceReader.of(ac.read(tuple(src)))
        tris, kind, used = deck_triangles(rr)
        if not len(tris):
            print(f"  {m}: no deck bound")
            continue
        g = to_godot(tris)
        out[m] = deck_doc(g, kind, used)
        lo, hi = g.reshape(-1, 3).min(0), g.reshape(-1, 3).max(0)
        print(f"  {m}: {len(tris)} triangles ({kind} children {used}), box {np.round(lo, 2)} .. {np.round(hi, 2)}")
    path = Path(os.environ.get("QC_BOAT_DECKS_OUT", str(REPO_ROOT / "gamedata" / "physics" / "boat_decks.json")))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"models": out}))
    print(f"{len(out)} boats -> {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
