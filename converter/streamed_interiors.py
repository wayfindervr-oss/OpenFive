"""The streamed-interiors index the script host reads (``gamedata/quest_interiors/interiors.json``).

    _tools\\py\\Scripts\\python.exe converter\\streamed_interiors.py [--out gamedata/quest_interiors]

ScriptHost.STREAMED_INTERIORS answers the scripts' interior and room queries (GET_INTERIOR_AT_COORDS with the world
loaded, GET_ROOM_KEY_FROM_ENTITY in natives_shops.room_key_at) for every MLO placement of the island, whatever pack
draws it: the island pack's index (``gamedata/quest/interiors.json``) leaves out the story-state interiors (since
10-30 the story pack builds those, ids ``<mlo>#s<n>``), so this index is the island's ``interior_index`` with no
story cut, one entry per placement with the island's ids (``<mlo>#<n>``). It is the same builder as the pack's
(build_quest_pack.interior_index: rooms, portals, boxes, timecycle modifiers, entity sets, lights), read from the
player's install through the key cache; nothing else is written. The file was lost on 11-07 (missions round 28).
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "quest_interiors"


def no_story_cut(_cfg):
    """interior_story's answer when every placement stays in this index (none is cut, no story part)."""
    return lambda _yn: (False, "")


def build(out: Path = OUT, log=print) -> list:
    import build_quest_pack as bqp
    import build_scene as bs
    bqp.set_pack("island")
    cfg = bqp.Config(rect=bqp.REGIONS["island"])
    cfg.interiors = bqp.ISLAND_INTERIORS
    bqp.INTERIOR_CFG = cfg
    out.mkdir(parents=True, exist_ok=True)
    bqp.QUEST_DIR = out                      # interior_index writes <QUEST_DIR>/interiors.json
    bqp.interior_story = no_story_cut        # every placement, the story layers' members too
    ms = bs.MapState()
    return bqp.interior_index(ms, cfg, log=log)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=OUT)
    a = ap.parse_args()
    out = a.out if a.out.is_absolute() else REPO_ROOT / a.out
    entries = build(out)
    print(f"streamed interiors: {len(entries)} instances -> {out / 'interiors.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
