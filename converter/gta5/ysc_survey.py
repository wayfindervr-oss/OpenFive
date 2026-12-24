"""Survey of every script program in the install (``python -m gta5.ysc_survey``).

Parses and verifies each ``.ysc`` (see ysc.py / ysc_ops.py), counts opcodes
and native call sites, collects the script names each program refers to
(string constants that name another script), and works out the story-mode
set: everything reachable from ``startup`` through those names, minus the
multiplayer families. Output goes to ``_tools/cache/ysc/survey.json``
(derived from game data, never committed).
"""

from __future__ import annotations

import argparse
import json
import os
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from .hashes import joaat
from .paths import cache_dir
from .ysc import ScriptProgram, parse_ysc
from .ysc_ops import NAMES, OP, sweep, verify

# Script families that belong to GTA Online (never part of the story set).
MP_PREFIXES = (
    "am_", "fm_", "fmmc", "mp_", "net_", "gb_", "freemode", "tuneables", "tunables", "globals_fmmc",
    "ugc_", "title_update", "pi_menu", "apparcade", "arcade_", "casino", "fixer_", "tuner_", "business_",
    "heist_island", "island_", "nightclub", "hacker_", "gr_", "bb_", "ba_", "sm_", "xm_",
    "ch_", "cs_", "vehicle_gen_controller_mp", "grid_arcade", "puzzle", "ggsm_", "degenatron", "wizard_",
    "camhedz", "scroll_arcade", "fm", "lobby", "mg_race", "range_modern_mp",
    "appmp", "appjipmp", "car_meet", "hangar_carmod", "arena_carmod", "golf_mp", "tennis_network_mp", "stripclub_mp",
    "pilot_school_mp", "clothes_shop_mp", "hairdo_shop_mp", "wardrobe_mp", "ob_mp_", "appbikerbusiness",
    "apphackerden", "appimportexport", "appsecuroserv", "appsecurohack", "appvlsi", "appextraction", "music_studio",
    "multistorey_garage", "sc_lb_global_block",
)

PUSH_INT = {
    OP["PUSH_CONST_U8"], OP["PUSH_CONST_S16"], OP["PUSH_CONST_U24"], OP["PUSH_CONST_U32"],
    *(OP[f"PUSH_CONST_{i}"] for i in range(8)),
}


def survey_dir() -> Path:
    return cache_dir() / "ysc"


def _int_of(ins) -> int | None:
    name = ins.name
    if name.startswith("PUSH_CONST_") and name[11:].isdigit():
        return int(name[11:])
    if ins.op in (OP["PUSH_CONST_U8"], OP["PUSH_CONST_S16"], OP["PUSH_CONST_U24"], OP["PUSH_CONST_U32"]):
        return ins.args[0]
    return None


def program_strings(prog: ScriptProgram) -> Counter[str]:
    """Constant strings the code pushes (``PUSH_CONST n; STRING``)."""
    out: Counter[str] = Counter()
    last = None
    for ins in sweep(prog.code):
        if ins.op == OP["STRING"] and last is not None:
            try:
                out[prog.string_at(last).decode("latin-1")] += 1
            except Exception:  # noqa: BLE001
                pass
        last = _int_of(ins)
    return out


def survey_one(args: tuple[str, str, frozenset]) -> dict:
    name, raw_path, name_hashes = args
    prog = parse_ysc(Path(raw_path).read_bytes(), name)
    rep = verify(prog)
    sites: Counter[int] = Counter()
    sig: dict[int, tuple[int, int]] = {}
    for ins in sweep(prog.code):
        if ins.op == OP["NATIVE"]:
            h = prog.natives[ins.args[2]]
            sites[h] += 1
            sig[h] = (ins.args[0], ins.args[1])
    strings = program_strings(prog)
    hash_refs: Counter[int] = Counter()
    for ins in sweep(prog.code):
        v = _int_of(ins)
        if v is not None and v in name_hashes:
            hash_refs[v] += 1
    return {
        "name": name,
        "code": len(prog.code),
        "statics": len(prog.statics),
        "args": prog.arg_count,
        "globals_block": prog.global_block,
        "globals": len(prog.globals),
        "natives": len(prog.natives),
        "strings_size": len(prog.strings),
        "instructions": rep.instructions,
        "functions": rep.functions,
        "errors": rep.errors[:20] if rep.errors else [],
        "error_count": len(rep.errors or []),
        "ops": {NAMES[k]: v for k, v in sorted((rep.op_counts or {}).items())},
        "native_sites": {f"{h:016X}": c for h, c in sites.items()},
        "native_sig": {f"{h:016X}": list(s) for h, s in sig.items()},
        "strings": dict(strings),
        "script_hash_refs": {f"{h:08X}": c for h, c in hash_refs.items()},
    }


def is_mp(name: str) -> bool:
    return name.startswith(MP_PREFIXES)


def script_refs(r: dict, names: set[str], by_hash: dict[int, str]) -> set[str]:
    """Other scripts a program names, by string or by joaat hash constant."""
    out = {s.lower() for s in r["strings"] if s.lower() in names}
    out |= {by_hash[int(h, 16)] for h in r.get("script_hash_refs", {}) if int(h, 16) in by_hash}
    out.discard(r["name"])
    return out


def story_set(results: dict[str, dict], root: str = "startup") -> list[str]:
    """Everything reachable from ``root``, minus the multiplayer families; but every script the root itself
    names is kept: startup requests the global-block registration programs (mp_registration,
    tunables_registration, title_update_registration, globals_fmmc*_registration ...) on every boot, story
    mode included, and waits until each has loaded. They only register global blocks; the MP scripts they
    refer to stay out (they are not followed)."""
    names = set(results)
    by_hash = {joaat(n): n for n in names}
    seen = {root}
    todo = [root]
    while todo:
        n = todo.pop()
        for t in script_refs(results[n], names, by_hash):
            if t in seen:
                continue
            if not is_mp(t):
                seen.add(t)
                todo.append(t)
            elif n == root:
                seen.add(t)
    return sorted(seen)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument("--only", nargs="*", default=None)
    a = ap.parse_args()
    from .ysc_install import story_scripts

    t0 = time.time()
    srcs = story_scripts()
    names = sorted(srcs) if not a.only else a.only
    paths = {}
    for n in names:
        srcs[n].raw()  # fill the cache in this process (archive handles do not pickle)
        from .ysc_install import raw_cache_dir

        e = srcs[n].entry
        paths[n] = str(raw_cache_dir() / f"{n}_{e.offset:x}_{e.size:x}.ysc")
    print(f"{len(names)} scripts cached in {time.time() - t0:.0f}s")
    results: dict[str, dict] = {}
    with ProcessPoolExecutor(a.jobs) as ex:
        hs = frozenset(joaat(n) for n in srcs)
        for r in ex.map(survey_one, [(n, paths[n], hs) for n in names], chunksize=4):
            results[r["name"]] = r
    story = story_set(results) if "startup" in results else []
    out = survey_dir()
    out.mkdir(parents=True, exist_ok=True)
    (out / "survey.json").write_text(json.dumps({"scripts": results, "story": story}), encoding="utf-8")
    bad = [n for n, r in results.items() if r["error_count"]]
    ins = sum(r["instructions"] for r in results.values())
    print(f"parsed {len(results)}/{len(names)}; verifier errors in {len(bad)}; {ins} instructions; "
          f"story set {len(story)} scripts; {time.time() - t0:.0f}s")
    for n in bad[:20]:
        print("  ", n, results[n]["errors"][:2])


if __name__ == "__main__":
    main()
