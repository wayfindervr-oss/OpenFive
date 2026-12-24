"""Timecycle modifier boxes of the story-mode map (env round 31).

Every ymap may carry ``timeCycleModifiers`` (CTimeCycleModifier: ``name`` (the timecycle modifier, timecycle_mods_*.xml),
``minExtents`` / ``maxExtents`` (GTA world box), ``percentage``, ``range`` (the distance over which it fades in outside the
box), ``startHour`` / ``endHour``). They are the game's own local looks (an area's grade, the desert's haze, a tunnel's
darkness); the runtime applies the one the camera stands in. Writes gamedata/env/tcmod_boxes.json:
``{"version": 1, "boxes": [{"name", "min", "max", "percentage", "range", "hours", "ymap"}]}`` (GTA axes).

    _tools\\py\\Scripts\\python.exe converter\\tcmod_boxes.py
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "env" / "tcmod_boxes.json"


def box_row(name, mn, mx, pct, rng, h0, h1, ymap: str) -> dict:
    """One CTimeCycleModifier as a json row (hash names as 0x hex; extents normalised min <= max)."""
    nm = name if isinstance(name, str) else f"0x{int(name or 0):08x}"
    a = [float(v) for v in mn[:3]]
    b = [float(v) for v in mx[:3]]
    lo = [min(x, y) for x, y in zip(a, b)]
    hi = [max(x, y) for x, y in zip(a, b)]
    return {"name": nm.lower(), "min": [round(v, 3) for v in lo], "max": [round(v, 3) for v in hi],
            "percentage": float(pct), "range": float(rng), "hours": [int(h0), int(h1)], "ymap": ymap}


def collect(log=print) -> list[dict]:
    import build_scene as bs
    from gta5.hashes import meta_hash
    from gta5.meta import ArrayRef, Meta, label
    ms = bs.MapState()
    out = []
    for yi in ms.active:
        y = ms.ymaps[yi]
        if (y["flags"] & 1) and y["name"] not in bs.STORY_IPLS:
            continue
        try:
            r = ms.ac.read(tuple(y["loc"]))
            m = Meta(r.system, r.graphics)
        except Exception:  # noqa: BLE001
            continue
        root = m.root()

        def fv(sv, k, d=None):
            v = sv.values.get(k)
            return sv.values.get(label(meta_hash(k)), d) if v is None else v
        arr = fv(root, "timeCycleModifiers")
        if not isinstance(arr, ArrayRef) or not arr.count:
            continue
        for t in m.array(arr):
            out.append(box_row(fv(t, "name", 0), fv(t, "minExtents", (0, 0, 0)), fv(t, "maxExtents", (0, 0, 0)),
                               fv(t, "percentage", 100.0), fv(t, "range", 0.0), fv(t, "startHour", 0), fv(t, "endHour", 24),
                               y["name"]))
    # names: the boxes store joaat hashes; resolve them against the exported timecycle modifiers (environment.json)
    envp = REPO_ROOT / "gamedata" / "env" / "environment.json"
    if envp.is_file():
        from gta5.hashes import joaat
        names = {f"0x{joaat(k):08x}": k for k in json.loads(envp.read_text()).get("tc_modifiers", {})}
        for b in out:
            b["name"] = names.get(b["name"], b["name"])
    log(f"tcmod boxes: {len(out)}, {sum(1 for b in out if not b['name'].startswith('0x'))} with a known modifier")
    return out


def main() -> int:
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else OUT
    rows = collect()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"version": 1, "boxes": rows}))
    print(f"wrote {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
