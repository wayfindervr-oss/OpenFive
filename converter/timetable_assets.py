"""The switch scenes' assets for the story pack (missions round 16).

player_timetable_scene (a character switch's arrival scene) and the ambient scripts near its places (the golf
club's golf_ai_foursome_putting) request ped models, props and clip dictionaries that no mission run requests,
so the chain's asset list (build/story_assets_chain.json, written by run_scripted_story.gd) never named them and
the headset waited on them forever (HAS_MODEL_LOADED / HAS_ANIM_DICT_LOADED stay false for an asset we do not
ship; the scene never asks IS_MODEL_VALID first, so there is no skip path to answer).

    _tools\\py\\Scripts\\python.exe converter\\timetable_assets.py --runs build\\tt_sweep \\
        [--scripts player_timetable_scene,golf_ai_foursome_putting] [--out build\\story_assets_timetable.json] \\
        [--gaps-out build\\tt_gaps.json]

* ``--runs``: harness outputs (run_scripted_story.gd ``--out`` files, a directory or a comma list); every
  ``gaps: {...}`` line is merged into ``--gaps-out`` ({"gaps": {...}}, the shape export_mission.py --from-dump
  reads: export them first);
* ``--scripts``: each script's static ped models and clip dictionaries (gta5.ysc_assets' cache) are added too
  (the scene table's other scenes, the golfers' clips), not its props / vehicles (shared library tables);
* ``--out``: a story asset list (pack_story.gd ``--assets``) of the names the gaps resolve to, plus those.

Names only (no game content); the output lives in the gitignored build/.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT, cache_dir  # noqa: E402

KINDS = {"ped models": "peds", "prop models": "props", "vehicle models": "vehicles", "clip dictionaries": "anims",
         "vehicle recordings": "recordings"}


def parse_gaps(texts: list[str]) -> dict[str, int]:
    """Every ``gaps: {...}`` line of harness outputs, merged (counts added)."""
    out: dict[str, int] = {}
    for t in texts:
        for line in t.splitlines():
            if line.startswith("gaps: "):
                for k, v in json.loads(line[len("gaps: "):]).items():
                    out[k] = out.get(k, 0) + int(v)
    return out


def story_list(located: dict[str, dict], static: list[dict], static_props: list[dict] | None = None) -> dict[str, list[str]]:
    """A pack_story asset list from gap_assets()' shape (kind -> {name: location}) and scripts' static lists
    (ysc_assets: their ped models and clip dictionaries; props only from ``static_props``, small ambient scripts
    without library tables)."""
    doc: dict[str, set[str]] = {v: set() for v in KINDS.values()}
    for kind, names in located.items():
        if kind in KINDS:
            doc[KINDS[kind]].update(n for n, loc in names.items() if loc)
    for s in static:
        doc["peds"].update(n for n, loc in s.get("ped models", {}).items() if loc)
        doc["anims"].update(n for n, loc in s.get("clip dictionaries", {}).items() if loc and n != "null")
    for s in static_props or []:
        doc["props"].update(n for n, loc in s.get("prop models", {}).items() if loc)
    return {k: sorted(v) for k, v in doc.items()}


def _run_texts(spec: str) -> list[str]:
    paths: list[Path] = []
    for p in spec.split(","):
        q = Path(p)
        paths += sorted(q.glob("*.txt")) if q.is_dir() else [q]
    return [p.read_text(encoding="utf-8", errors="replace") for p in paths if p.is_file()]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", required=True)
    ap.add_argument("--scripts", default="player_timetable_scene,golf_ai_foursome_putting")
    ap.add_argument("--props-from", default="golf_ai_foursome_putting",
                    help="scripts whose static prop models are added too (the golfers' clubs and balls)")
    ap.add_argument("--out", default=str(REPO_ROOT / "build" / "story_assets_timetable.json"))
    ap.add_argument("--gaps-out", default=str(REPO_ROOT / "build" / "tt_gaps.json"))
    a = ap.parse_args()
    gaps = {k: v for k, v in parse_gaps(_run_texts(a.runs)).items()
            if k.split(": ")[0] in ("model", "clip dictionary", "vehicle recording")}
    Path(a.gaps_out).write_text(json.dumps({"gaps": gaps}, indent=1))
    print(f"{len(gaps)} gaps -> {a.gaps_out}")
    from export_mission import gap_assets  # noqa: E402 (the install's index: names and locations)

    located = gap_assets([a.gaps_out])
    static = []
    for s in a.scripts.split(","):
        p = cache_dir() / "ysc" / f"assets_{s}.json"
        if not p.is_file():
            raise SystemExit(f"{p} missing: run python -m gta5.ysc_assets {s}")
        static.append(json.loads(p.read_text(encoding="utf-8")))
    props = [json.loads((cache_dir() / "ysc" / f"assets_{s}.json").read_text(encoding="utf-8"))
             for s in a.props_from.split(",") if s]
    doc = story_list(located, static, props)
    Path(a.out).write_text(json.dumps(doc, indent="\t"))
    print(f"-> {a.out}: " + ", ".join(f"{k} {len(v)}" for k, v in doc.items()))
    for k, v in located.items():
        if v:
            print(f"  from runs: {k}: {sorted(v)}")


if __name__ == "__main__":
    main()
