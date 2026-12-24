"""Step 1 round 20: the level-2 cells' open radii (their level-1 LOD entities'
lodDist x LOD1_DRAW_SCALE, ``build_quest_pack.level2_open_radius``) for a pack
built before the manifest carried them, as "<cell id> <radius>" lines for the
streamer's desktop calibration variable QC_CELL_RADII (streamer.gd). Checks
that gather() + build_cells() reproduce the pack's cells first (as
lod_scale_preview.py does).

    _tools\\py\\Scripts\\python.exe converter\\cell_radii.py --out captures\\step1_r21\\cell_radii.txt
    QC_CELL_RADII=<that file> Godot --path . -- --world=quest --quality=<preset> --capture=quest_lod_probe
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True)
    ap.add_argument("--manifest", default=str(bq.QUEST_DIR / "manifest.json"))
    a = ap.parse_args()
    ms = bs.MapState()
    cfg = bq.Config(rect=bq.REGIONS["island"])
    cfg.interiors = bq.ISLAND_INTERIORS
    bq.INTERIOR_CFG = cfg
    nodes = bq.gather(ms, cfg, log=lambda *x: None)
    cells, _subs = bq.build_cells(nodes)
    man = json.loads(Path(a.manifest).read_text())
    mc = man["cells"]
    if len(mc) != len(cells) or any(int(m["level"]) != c.level or list(m["children"]) != c.children for m, c in zip(mc, cells)):
        print("the pack's cells do not match gather() + build_cells(): rebuild or check out the pack's converter")
        return 1
    bq.level2_open_radius(cells, nodes)
    rows = [f"{c.id} {c.open_r:.1f}" for c in cells if c.level == 2 and c.open_r > 0]
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(rows) + "\n")
    rs = sorted(c.open_r for c in cells if c.level == 2 and c.open_r > 0)
    print(f"{len(rows)} level-2 cell radii -> {out} (min {rs[0]:.0f}, median {rs[len(rs) // 2]:.0f}, max {rs[-1]:.0f} m)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
