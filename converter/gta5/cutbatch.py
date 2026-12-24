"""Batch export of the story cutscenes, mission by mission in story order.

    _tools\\py\\Scripts\\python.exe -m gta5.cutbatch [--missions prologue1,armenian1] [--first N] [--jobs 4] [--list]

(run from ``converter/``.) Which cutscenes a mission can play comes from its script: every cutscene
name its program spells out (string literals, gta5.ysc_survey ``strings``) that is a cutscene of the
install. Missions go in STORY_ORDER (the story missions' script names in the order the story plays
them, from the public mission list; the flow's own order can replace it), then every other story script
that names a cutscene (strands, random characters) alphabetically. Cutscenes already exported
(``gamedata/cutscenes/index.json``) are skipped; progress goes to ``<cache>/cutscenes/batch.json``.
The cutscene's models (peds, props, vehicles) are the mission export's (converter/export_mission.py
--runtime reads them through cutfile.cut_models).
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import traceback
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .cutexport import OUT, export_cutscene  # noqa: E402
from .paths import cache_dir  # noqa: E402

STORY_ORDER = """
prologue1 armenian1 armenian2 franklin0 armenian3 family1 family2 lester1 family3 jewelry_setup1 jewelry_prep1a
jewelry_prep1b jewelry_prep2a jewelry_heist trevor1 chinese1 chinese2 trevor2 trevor3 family4 fbi1 franklin1 fbi2
lamar1 fbi3 fbi4_intro fbi4_prep1 fbi4_prep2 fbi4_prep3 fbi4_prep4 fbi4_prep5 fbi4 family5 docks_setup docks_prep1
docks_prep2b docks_heista docks_heistb carsteal1 carsteal2 martin1 family6 exile1 exile2 exile3 rural_bank_setup
rural_bank_prep1 rural_bank_heist carsteal3 carsteal4 solomon1 trevor4 michael1 michael2 michael3 solomon2 solomon3
franklin2 fbi5a agency_heist1 agency_prep1 agency_heist2 agency_heist3a agency_heist3b michael4 finale_intro
finale_heist_prepa finale_heist_prepb finale_heist_prepc finale_heist_prepd finale_heist_prepeamb finale_heist1
finale_heist2_intro finale_heist2a finale_heist2b finale_credits finalea finaleb finalec1 finalec2
""".split()


def mission_cutscenes() -> dict[str, list[str]]:
    sv = json.loads((cache_dir() / "cutscenes" / "survey.json").read_text())["cutscenes"]
    cuts = set(sv)
    ysv = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    out: dict[str, list[str]] = {}
    for n in ysv.get("story", []):
        names = sorted({s.lower() for s in ysv["scripts"].get(n, {}).get("strings", {}) if s.lower() in cuts})
        if names:
            out[n] = names
    return out


def ordered(mc: dict[str, list[str]]) -> list[str]:
    first = [m for m in STORY_ORDER if m in mc]
    return first + sorted(m for m in mc if m not in first)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--missions", default="")
    ap.add_argument("--first", type=int, default=0, help="only the first N missions of the story order")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--no-faces", action="store_true")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    mc = mission_cutscenes()
    order = [m.strip() for m in a.missions.split(",") if m.strip()] or ordered(mc)
    if a.first:
        order = order[: a.first]
    if a.list:
        seen: set[str] = set()
        for m in order:
            new = [c for c in mc.get(m, []) if c not in seen]
            seen |= set(new)
            print(f"{m}: {len(mc.get(m, []))} cutscenes, {len(new)} new: {' '.join(new)}")
        print(f"{len(order)} missions, {len(seen)} cutscenes")
        return
    idx_p = OUT / "index.json"
    prog_p = cache_dir() / "cutscenes" / "batch.json"
    prog = json.loads(prog_p.read_text()) if prog_p.is_file() else {}
    for m in order:
        for c in mc.get(m, []):
            done = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
            if c in done:
                continue
            t0 = time.time()
            try:
                export_cutscene(c, faces=not a.no_faces, jobs=a.jobs)
                prog[c] = {"mission": m, "ok": True, "s": round(time.time() - t0, 1)}
            except Exception as ex:  # noqa: BLE001
                prog[c] = {"mission": m, "ok": False, "error": f"{type(ex).__name__}: {ex}",
                           "trace": traceback.format_exc()[-800:]}
                print(f"{c}: FAILED {ex}")
            prog_p.write_text(json.dumps(prog, indent=1))
    ok = sum(1 for v in prog.values() if v.get("ok"))
    print(f"batch: {ok} exported, {len(prog) - ok} failed -> {prog_p}")


if __name__ == "__main__":
    main()
