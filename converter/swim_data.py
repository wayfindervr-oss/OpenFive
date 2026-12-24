"""Swimming (water round 10-27) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\swim_data.py
        -> gamedata/anims/<swim dict>/<clip>.tres (+ anims/index.json), gamedata/physics/swim.json

* The swimming clip dictionaries (x64c.rpf anim/ingame/clip_swimming@.rpf, the patchday1ng copy of swimming@swim):
  the surface swim (swimming@swim / swimming@base: idle, swim, sprint swim, dive), the first-person sets, and the
  ladders' water mounts (ladderswatermounts: climbing out onto a ladder). Their movers give the swim speeds at run time
  (scripts/player/swim.gd).
* ``common/data/taskdata.meta`` (CTaskDataInfo): per ped type SurfaceSwimmingDepthOffset (how deep a surface-swimming
  ped's root sits: 0.9 m for STANDARD_PED).

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "physics" / "swim.json"
SWIM_DICTS = ["swimming@base", "swimming@swim", "swimming@first_person", "swimming@first_person@",
              "swimming@first_person@diving", "swimming@first_person@swimming", "ladderswatermounts"]


def parse_task_data(xml: bytes | str) -> dict[str, dict[str, float]]:
    """taskdata.meta: CTaskDataInfo name -> its SurfaceSwimmingDepthOffset (and SwimmingWanderPointRange when set)."""
    out: dict[str, dict[str, float]] = {}
    for it in ET.fromstring(xml).iter("Item"):
        if it.get("type") != "CTaskDataInfo":
            continue
        name = (it.findtext("Name") or "").strip()
        d: dict[str, float] = {}
        for key in ("SurfaceSwimmingDepthOffset", "SwimmingWanderPointRange"):
            e = it.find(key)
            if e is not None and e.get("value") is not None:
                d[key] = round(float(e.get("value")), 4)
        if name:
            out[name] = d
    return out


def _read_common(name: str) -> bytes | None:
    """A file of common.rpf's data folder (update.rpf's copy first)."""
    from gta5.keys import load_keys
    from gta5.paths import gta5_dir
    from gta5.rpf import RpfArchive, walk
    keys = load_keys()
    for rel in ("update/update.rpf", "common.rpf"):
        a = RpfArchive.open(gta5_dir() / rel, keys, rel)
        for ar in walk(a, on_error=lambda *_x: None):
            for e in ar.files():
                if e.name.lower() == name:
                    d = ar.read(e)
                    if isinstance(d, (bytes, bytearray)):
                        return bytes(d)
    return None


def main(argv: list[str] | None = None) -> int:
    from gta5.ysc_assets import FileIndex
    from export_mission import export_clips
    fidx = FileIndex()
    dicts = {d: fidx.locate("ycd", d) for d in SWIM_DICTS}
    res = export_clips(dicts)
    td = _read_common("taskdata.meta")
    doc = {"source": "the install's clip_swimming@.rpf, ladderswatermounts and common/data/taskdata.meta",
           "dicts": {d: v for d, v in res.items()}, "task_data": parse_task_data(td) if td else {}}
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, indent=1))
    print(f"swim: {sum(int(v.get('clips', 0)) for v in res.values())} clips in {len(res)} dictionaries, "
          f"task data {len(doc['task_data'])} types -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
