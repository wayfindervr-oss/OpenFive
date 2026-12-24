"""The game's named zones for the optional world menu's travel page (FORMATS "Optional modes (not 1:1)" > "World menu").

    set QUESTCITY_CACHE=<repo>\\_tools\\cache   (a worktree without its own _tools)
    _tools\\py\\Scripts\\python.exe converter\\world_zones.py
        -> gamedata/ui/world_zones.json

``popzone.ipl`` (the title update's ``update.rpf common/data/levels/gta5`` copy) lists every zone box with its text
label: ``Z_GOLF1, x0, y0, z0, x1, y1, z1, GOLF, ...``. The label is the key of the zone's name in the game's text
tables (``GOLF`` -> the global table's zone name), the one the HUD's area name shows. The boxes of one label are
grouped; each zone keeps its boxes (GTA x / y) and their area, largest first. Nothing here is the game's text: the
menu looks the label up in the player's exported text tables at run time.

Written from the player's own files only (gitignored gamedata/).
"""

from __future__ import annotations

import json
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "ui" / "world_zones.json"
POPZONE = ("update/update.rpf", "common/data/levels/gta5/popzone.ipl")


@dataclass
class Zone:
    label: str
    boxes: list[list[float]] = field(default_factory=list)   # [x0, y0, x1, y1] (GTA world), largest first

    @property
    def area(self) -> float:
        return sum((b[2] - b[0]) * (b[3] - b[1]) for b in self.boxes)

    def to_json(self) -> dict:
        return {"label": self.label, "boxes": [[round(v, 2) for v in b] for b in self.boxes],
                "area": round(self.area, 1)}


def group_zones(boxes: list) -> list[Zone]:
    """popzone boxes (gta5.population.ZoneBox) grouped by label, boxes largest first, zones by label."""
    by: dict[str, Zone] = {}
    for b in boxes:
        lab = str(b.label).strip()
        if not lab:
            continue
        z = by.setdefault(lab.upper(), Zone(lab.upper()))
        z.boxes.append([float(b.min[0]), float(b.min[1]), float(b.max[0]), float(b.max[1])])
    for z in by.values():
        z.boxes.sort(key=lambda r: -(r[2] - r[0]) * (r[3] - r[1]))
    return sorted(by.values(), key=lambda z: z.label)


def main() -> int:
    from gta5 import population as pop
    from gta5.assets import ArchiveCache
    ac = ArchiveCache()
    boxes = pop.parse_popzone_ipl(ac.read(POPZONE).decode("utf-8", "replace"))
    zones = group_zones(boxes)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps({"source": "/".join(POPZONE), "zones": [z.to_json() for z in zones]}, indent=1))
    print(f"world zones: {len(boxes)} boxes, {len(zones)} labels -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
