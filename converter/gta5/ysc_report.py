"""Native coverage and the ranked blocker report (``python -m gta5.ysc_report``).

Scopes:

* ``boot``: the scripts the boot sequence runs (startup, main and what they
  start, from the last ``ysc_run`` log when present, else startup + main);
* ``prologue``: prologue1;
* ``franklin_lamar``: armenian1 (the first Franklin mission);
* ``story``: the whole story set from the survey.

For each scope: distinct natives, how many are named (and by which
source), how many the engine binds (scripts/script_vm/natives/*.gd), and the
ranked list of natives that block the scope: called but not bound, by
call-site count. Output: ``_tools/cache/ysc/report.json`` and a printed
summary (native names and counts only, no script content).
"""

from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path

from .paths import REPO_ROOT, cache_dir
from .ysc_natives import NativeResolver

NATIVES_DIR = REPO_ROOT / "scripts" / "script_vm" / "natives"


def engine_bound() -> set[str]:
    """Native names (no namespace) the engine binding layer registers."""
    out: set[str] = set()
    for p in sorted(NATIVES_DIR.glob("*.gd")):
        out |= set(re.findall(r'"([A-Z][A-Z0-9_]{2,})"', p.read_text(encoding="utf-8")))
    return out


def scope_sites(survey: dict, names: list[str]) -> Counter[int]:
    c: Counter[int] = Counter()
    for n in names:
        r = survey["scripts"].get(n)
        if r:
            for h, k in r["native_sites"].items():
                c[int(h, 16)] += k
    return c


def summarize(sites: Counter[int], resolver: NativeResolver, bound: set[str]) -> dict:
    by_source: Counter[str] = Counter()
    named = implemented = 0
    blockers = []
    for h, k in sites.most_common():
        nm = resolver.resolve(h)
        by_source[nm.source] += 1
        short = nm.info.name if nm.info else None
        if nm.info:
            named += 1
        if short and short in bound:
            implemented += 1
            continue
        blockers.append({"native": nm.label, "named": nm.info is not None, "source": nm.source, "call_sites": k})
    total = len(sites)
    return {
        "natives": total,
        "call_sites": sum(sites.values()),
        "named": named,
        "named_by_source": dict(by_source),
        "bound": implemented,
        "bound_share": round(implemented / total, 4) if total else 0.0,
        "bound_site_share": round(sum(sites[h] for h in sites if (resolver.resolve(h).info and
                                                                 resolver.resolve(h).info.name in bound)) /
                                  max(sum(sites.values()), 1), 4),
        "blockers": blockers,
    }


UI_NAMESPACES = ("HUD", "GRAPHICS", "CAM", "AUDIO", "PAD")
_MOVIE_REQUESTS = {"REQUEST_SCALEFORM_MOVIE", "REQUEST_SCALEFORM_MOVIE_INSTANCE",
                   "REQUEST_SCALEFORM_MOVIE_SKIP_RENDER_WHILE_PAUSED", "REQUEST_SCALEFORM_MOVIE_WITH_IGNORE_SUPER_WIDESCREEN"}
_MOVIE_METHODS = {"BEGIN_SCALEFORM_MOVIE_METHOD", "BEGIN_SCALEFORM_MOVIE_METHOD_ON_FRONTEND",
                  "BEGIN_SCALEFORM_MOVIE_METHOD_ON_FRONTEND_HEADER", "BEGIN_SCALEFORM_SCRIPT_HUD_MOVIE_METHOD"}


def ui_surface(survey: dict, resolver: NativeResolver) -> dict:
    """UI natives, requested movie names and method names across the story
    set (counts of call sites; the string arguments are the constant pushed
    right before the call). See scripts/script_vm/UI_CALL_SURFACE.md."""
    from .ysc_install import story_scripts
    from .ysc_ops import sweep

    per_ns: Counter[str] = Counter()
    natives: Counter[str] = Counter()
    for n in survey["story"]:
        for h, k in survey["scripts"][n]["native_sites"].items():
            info = resolver.resolve(int(h, 16)).info
            if info and info.namespace in UI_NAMESPACES:
                per_ns[info.namespace] += k
                natives[info.full] += k
    movies: Counter[str] = Counter()
    methods: Counter[str] = Counter()
    srcs = story_scripts()
    for n in survey["story"]:
        prog = srcs[n].load()
        last: list = []
        for ins in sweep(prog.code):
            nm = ins.name
            if nm == "STRING" and last and isinstance(last[-1], int):
                try:
                    last[-1] = prog.string_at(last[-1]).decode("latin-1")
                except Exception:  # noqa: BLE001
                    last[-1] = None
                continue
            if nm.startswith("PUSH_CONST_") and nm[11:].isdigit():
                last.append(int(nm[11:]))
            elif nm in ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32"):
                last.append(ins.args[0])
            elif nm == "NATIVE":
                info = resolver.resolve(prog.natives[ins.args[2]]).info
                if info and last and isinstance(last[-1], str):
                    if info.name in _MOVIE_REQUESTS:
                        movies[last[-1]] += 1
                    elif info.name in _MOVIE_METHODS:
                        methods[last[-1]] += 1
                last = []
            else:
                last.append(None)
            last = last[-4:]
    return {"namespace_sites": dict(per_ns), "natives": natives.most_common(), "movies": movies.most_common(),
            "methods": methods.most_common()}


def main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--ui", action="store_true", help="also compute the UI call surface (ui_surface.json)")
    a = ap.parse_args()
    survey = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    resolver = NativeResolver.load()
    bound = engine_bound()
    run_path = cache_dir() / "ysc" / "runs" / "startup+main.json"
    boot = ["startup", "main"]
    if run_path.is_file():
        run = json.loads(run_path.read_text(encoding="utf-8"))
        boot = sorted({n.lower() for n in run.get("scripts_started", [])} | set(boot))
    scopes = {
        "boot": boot,
        "prologue": ["prologue1"],
        "franklin_lamar": ["armenian1"],
        "story": survey["story"],
    }
    report = {"engine_bound_names": len(bound)}
    for key, names in scopes.items():
        report[key] = {"scripts": names if key != "story" else len(names), **summarize(scope_sites(survey, names), resolver, bound)}
    # combined ranking for the prologue and the first Franklin mission
    both = scope_sites(survey, ["prologue1", "armenian1"])
    report["ranked_prologue_and_first_mission"] = summarize(both, resolver, bound)["blockers"]
    out = cache_dir() / "ysc" / "report.json"
    out.write_text(json.dumps(report, indent=1), encoding="utf-8")
    print(f"engine binds {len(bound)} native names")
    for key in scopes:
        r = report[key]
        print(f"{key:15s} natives {r['natives']:5d}  sites {r['call_sites']:7d}  named {r['named']:5d}  "
              f"bound {r['bound']:4d} ({100 * r['bound_share']:.1f}% of natives, {100 * r['bound_site_share']:.1f}% of sites)  "
              f"sources {r['named_by_source']}")
    print("\nTop blockers, prologue1 + armenian1 (call sites):")
    for b in report["ranked_prologue_and_first_mission"][:40]:
        print(f"  {b['call_sites']:5d}  {b['native']}  [{b['source']}]")
    print(f"\nwritten {out}")
    if a.ui:
        ui = ui_surface(survey, resolver)
        (cache_dir() / "ysc" / "ui_surface.json").write_text(json.dumps(ui, indent=1), encoding="utf-8")
        print("UI natives by namespace:", ui["namespace_sites"])


if __name__ == "__main__":
    main()
