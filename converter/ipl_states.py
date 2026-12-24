"""IPL (script-managed ymap) states of the player's save, for the Quest pack's map state.

    _tools\\py\\Scripts\\python.exe converter\\ipl_states.py names   # -> bar\\ipl_names.txt
    _tools\\py\\Scripts\\python.exe converter\\ipl_states.py diff    # bar\\reference\\ipl_states_live.csv vs STORY_IPLS
    _tools\\py\\Scripts\\python.exe converter\\ipl_states.py sets    # interior_sets_live.csv -> the entity-set profile

``names`` lists every script-flagged ymap of the active map (CMapData.flags
bit 0, with entities, and their ``_lod`` ymaps), the names the game's
IS_IPL_ACTIVE takes. The capture script (tools/gta5_capture/QuestCityCapture.3.cs,
``bar\\run_ipl_states.flag`` or F6) queries each in the running game and writes
``bar\\reference\\ipl_states_live.csv`` with the save point (clock, date,
character). ``diff`` compares that with ``build_scene.STORY_IPLS`` and prints
the set the pack should use (no game data in the output: ymap names only).
"""
from __future__ import annotations

import csv
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

NAMES = REPO_ROOT / "bar" / "ipl_names.txt"
LIVE = REPO_ROOT / "bar" / "reference" / "ipl_states_live.csv"
SETS = REPO_ROOT / "bar" / "interior_sets.txt"
SETS_LIVE = REPO_ROOT / "bar" / "reference" / "interior_sets_live.csv"


def interior_lines() -> list[str]:
    """"<interior>,<x>,<y>,<z>,<set>;<set>..." for every built interior with
    known entity-set names (build_quest_pack.KNOWN_ENTITY_SETS), at its placement."""
    import build_quest_pack as q
    import build_scene as bs
    ms = bs.MapState()
    out = []
    for region, names in (("island", q.ISLAND_INTERIORS), ("yankton", ("v_cashdepot",))):
        cfg = q.Config(rect=q.REGIONS[region])
        cfg.yankton = region == "yankton"
        cfg.interiors = names
        for h, ipos, _R, _yn in q.interior_instances(ms, cfg):
            nm = ms.idx.names.get(h, f"0x{h:08x}").lower()
            sets = q.KNOWN_ENTITY_SETS.get(nm)
            if sets:
                out.append(f"{nm},{ipos[0]:.2f},{ipos[1]:.2f},{ipos[2] + 1.0:.2f}," + ";".join(sets))
    return out


def script_ymaps() -> list[str]:
    import build_scene as bs
    ms = bs.MapState()
    out = set()
    for i in ms.active:
        y = ms.ymaps[i]
        if y["flags"] & 1:
            out.add(y["name"])
    return sorted(out)


def read_live(path: Path = LIVE) -> tuple[dict, dict[str, bool]]:
    meta: dict = {}
    rows: dict[str, bool] = {}
    with open(path, newline="") as f:
        lines = [ln for ln in f]
    for ln in lines:
        if ln.startswith("#"):
            k, _, v = ln[1:].strip().partition(" ")
            meta[k] = v
    for r in csv.DictReader(ln for ln in lines if not ln.startswith("#")):
        rows[r["name"]] = r["active"].strip() == "1"
    return meta, rows


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "names"
    if cmd == "names":
        names = script_ymaps()
        NAMES.parent.mkdir(parents=True, exist_ok=True)
        NAMES.write_text("\n".join(names) + "\n")
        print(f"{len(names)} script-flagged ymaps -> {NAMES}")
        lines = interior_lines()
        SETS.write_text("\n".join(lines) + "\n")
        print(f"{len(lines)} interiors with entity sets -> {SETS}")
        return 0
    if cmd == "sets":
        import build_quest_pack as q
        rows = list(csv.DictReader(open(SETS_LIVE, newline="")))
        meta, _live = read_live() if LIVE.is_file() else ({}, {})
        lines = ["# Interior entity sets of the user's save (bar/reference/interior_sets_live.csv);",
                 "# \"<interior>:<set> 1|0\" (-1 in the capture: the interior's IPL is not active: left out).",
                 *[f"# {k} {v}" for k, v in meta.items()]]
        for r in rows:
            if r["active"].strip() in ("0", "1"):
                lines.append(f"{r['interior']}:{r['set']} {r['active'].strip()}")
        q.ENTITY_SET_PROFILE.write_text("\n".join(lines) + "\n")
        print(f"{len(lines) - 2 - len(meta)} entity-set states -> {q.ENTITY_SET_PROFILE}")
        return 0
    if cmd == "diff":
        import build_scene as bs
        meta, live = read_live()
        print("save point: " + ", ".join(f"{k} {v}" for k, v in meta.items()))
        on = {n for n, a in live.items() if a}
        print(f"{len(on)} of {len(live)} active in the save")
        print("to add to STORY_IPLS:", sorted(on - bs.STORY_IPLS))
        print("in STORY_IPLS but not active in the save:", sorted(bs.STORY_IPLS - on))
        return 0
    print(__doc__)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
