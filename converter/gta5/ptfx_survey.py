"""Survey of every particle asset dictionary (``.ypt``) in the install: parse coverage and references.

    cd converter
    ..\\_tools\\py\\Scripts\\python.exe -m gta5.ptfx_survey [--jobs N] [--relist] [--only name ...]

Writes ``<cache>/ptfx/listing.json`` (every ``.ypt`` copy with its archive) and ``<cache>/ptfx/survey.json``
(per copy: counts, behaviours, shader templates, unresolved references, errors; per name: the winning
story copy; the cutscene and script uses), then prints the summary. Derived from the player's files:
cache only.

A copy passes when ``gta5.ptfx.parse_ypt`` reads it completely: every rule dictionary entry's name
hashes to its key, every behaviour type and keyframe-prop name is a known public identifier, every
keyframe value is finite, each behaviour's prop pointer list points at exactly its inline props, every
event emitter's rule pointers agree with its rule names, every embedded texture and model decodes. The
reference check then lists names a dictionary uses but does not define (searched in the dictionary,
then in ``core``, as the game shares core's assets).

Winning copy (story mode, PC): ``update/update.rpf/x64/patch/data/effects/ptfx_hi.rpf`` (the high-quality
set: the PC game's particle setting at High and above) > ``update ... ptfx.rpf`` > ``x64d.rpf/data/effects/ptfx.rpf``;
Online packs (``dlcpacks/mp*``, ``dlc_patch/mp*``) are surveyed but are not story assets.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
import traceback
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .hashes import joaat  # noqa: E402
from .keys import load_keys  # noqa: E402
from .paths import cache_dir, gta5_dir  # noqa: E402
from .rpf import BinaryEntry, RpfArchive, find_install_rpfs  # noqa: E402


def out_dir() -> Path:
    return cache_dir() / "ptfx"


# --- listing --------------------------------------------------------------------------------------

def _list_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict[str, list] = {"ypt": [], "errors": []}

    def visit(a: RpfArchive) -> None:
        for e in a.files():
            if isinstance(e, BinaryEntry) and e.ext == "rpf":
                try:
                    visit(a.open_nested(e))
                except Exception as ex:  # noqa: BLE001
                    out["errors"].append(f"{a.path}/{a.entry_path(e)}: {ex}")
                continue
            if e.ext == "ypt":
                out["ypt"].append([a.path, a.entry_path(e), e.stored_size])

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception as ex:  # noqa: BLE001
        out["errors"].append(f"{rel}: {ex}")
    return out


def load_listing(jobs: int, rebuild: bool = False) -> dict:
    p = out_dir() / "listing.json"
    if p.is_file() and not rebuild:
        return json.loads(p.read_text())
    root = gta5_dir()
    rpfs = sorted((str(x) for x in find_install_rpfs(root)), key=lambda x: -os.path.getsize(x))
    total: dict[str, list] = {"ypt": [], "errors": []}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_list_top, rpfs, [str(root)] * len(rpfs)):
            for k, v in part.items():
                total[k].extend(v)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(total))
    return total


def is_online(archive: str) -> bool:
    a = archive.lower()
    return "/mp" in a and ("dlcpacks/" in a or "dlc_patch/" in a)


def copy_rank(archive: str) -> int:
    a = archive.lower()
    if is_online(a):
        return 9
    if a.startswith("update/") and a.endswith("ptfx_hi.rpf"):
        return 0
    if a.startswith("update/") and a.endswith("ptfx.rpf"):
        return 1
    if a.endswith("ptfx_hi.rpf"):
        return 2
    if a.endswith("ptfx.rpf"):
        return 3
    return 5  # ptfx_lo: the low-quality set


def winners(listing: dict) -> dict[str, list]:
    """fxlist name -> winning [archive, entry] (story copies first, then Online-only names)."""
    by: dict[str, list[list]] = defaultdict(list)
    for a, e, s in listing["ypt"]:
        by[e.rsplit("/", 1)[-1][:-4].lower()].append([a, e, s])
    return {n: min(v, key=lambda l: (copy_rank(l[0]), l[0])) for n, v in by.items()}


# --- one copy -------------------------------------------------------------------------------------

_CORE = None


def _core():
    global _CORE
    if _CORE is None:
        from .assets import ArchiveCache
        from .ptfx import parse_ypt

        ac = ArchiveCache()
        _CORE = parse_ypt(ac.read(("update/update.rpf/x64/patch/data/effects/ptfx_hi.rpf", "core.ypt")),
                          with_textures=False, with_drawables=True)
        ac.close()
    return _CORE


def survey_copy(loc: list) -> dict:
    from .assets import ArchiveCache
    from .ptfx import check_references, parse_ypt

    a, e, _s = loc
    r: dict = {"archive": a, "entry": e, "ok": False}
    t0 = time.time()
    ac = ArchiveCache()
    try:
        res = ac.read((a, e))
        r["version"] = res.version
        fx = parse_ypt(res)
        r["name"] = fx.name
        r["textures"] = len(fx.textures.textures) if fx.textures else 0
        r["drawables"] = len(fx.drawables)
        r["effects"] = len(fx.effect_rules)
        r["emitters"] = len(fx.emitter_rules)
        r["particles"] = len(fx.particle_rules)
        r["events"] = sum(len(x.emitters) for x in fx.effect_rules.values())
        r["kfps"] = sum(1 for _ in _iter_kfps(fx))
        r["keys"] = sum(len(k.keys) for k in _iter_kfps(fx))
        r["behaviours"] = dict(Counter(b.kind for p in fx.particle_rules.values() for b in p.behaviours))
        r["shaders"] = dict(Counter(f"{p.shader}/{p.technique}" for p in fx.particle_rules.values()))
        r["draw"] = dict(Counter(("model" if p.drawables else "trail" if p.behaviour("Trail") else
                                  "sprite" if p.behaviour("Sprite") else "none") for p in fx.particle_rules.values()))
        r["domains"] = dict(Counter(d.kind for m in fx.emitter_rules.values()
                                    for d in (m.creation, m.target, m.attractor) if d))
        r["warnings"] = fx.warnings
        core = None if fx.name == "core" else _core()
        r["unresolved"] = check_references(fx, core)
        r["effect_names"] = sorted(fx.effect_rules)
        r["ok"] = not fx.warnings
    except Exception as ex:  # noqa: BLE001
        r["error"] = f"{type(ex).__name__}: {ex}"
        r["trace"] = traceback.format_exc(limit=4)
    finally:
        ac.close()
    r["seconds"] = round(time.time() - t0, 2)
    return r


def _iter_kfps(fx):
    for e in fx.effect_rules.values():
        yield from e.kfps.values()
    for m in fx.emitter_rules.values():
        yield from m.kfps.values()
        for d in (m.creation, m.target, m.attractor):
            if d:
                yield from d.kfps.values()
    for p in fx.particle_rules.values():
        for b in p.behaviours:
            yield from b.kfps.values()


# --- uses -----------------------------------------------------------------------------------------

def cutscene_uses(names: set[str]) -> dict:
    """Particle objects and PLAY_PARTICLE_EFFECT events of every story cutscene (from the cutscene survey's
    listing and winners), with the dictionary and effect each names."""
    from .assets import ArchiveCache
    from .cutfile import parse_cut
    from . import cutsurvey

    lst = cutsurvey.out_dir() / "listing.json"
    sv = cutsurvey.out_dir() / "survey.json"
    if not lst.is_file() or not sv.is_file():
        return {"error": "cutscene survey missing (run gta5.cutsurvey)"}
    listing = json.loads(lst.read_text())
    win, _swin, _all = cutsurvey.index(listing)
    story = {n for n, r in json.loads(sv.read_text())["cutscenes"].items() if r.get("story")}
    by_hash = {joaat(n): n for n in names}
    ac = ArchiveCache()
    out: dict = {"cutscenes": {}, "pairs": {}}
    for n in sorted(story):
        loc = win.get(n)
        if not loc:
            continue
        try:
            cf = parse_cut(bytes(ac.read((loc[0], loc[1]))), n)
        except Exception:  # noqa: BLE001
            continue
        objs = {}
        for o in cf.objects.values():
            if o.kind in ("particle_effect", "animated_particle_effect"):
                lh = int(o.fields.get("athFxListHash") or 0)
                objs[o.id] = [by_hash.get(lh, f"0x{lh:08X}"), int(o.fields.get("StreamingName") or 0)]
        if not objs:
            continue
        plays = Counter(e.object_id for e in cf.events if e.id == 24)
        out["cutscenes"][n] = {"objects": len(objs), "plays": sum(plays.values())}
        for oid, (fl, fh) in objs.items():
            k = f"{fl}|{fh:08x}"
            d = out["pairs"].setdefault(k, {"objects": 0, "plays": 0, "cutscenes": []})
            d["objects"] += 1
            d["plays"] += plays.get(oid, 0)
            if n not in d["cutscenes"]:
                d["cutscenes"].append(n)
    ac.close()
    return out


# --- main -----------------------------------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 4) - 1))
    ap.add_argument("--relist", action="store_true")
    ap.add_argument("--only", nargs="*", help="fxlist names (default: every copy)")
    args = ap.parse_args(argv)
    t0 = time.time()
    listing = load_listing(args.jobs, args.relist)
    locs = listing["ypt"]
    if args.only:
        want = {x.lower() for x in args.only}
        locs = [l for l in locs if l[1].rsplit("/", 1)[-1][:-4].lower() in want]
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        rs = list(ex.map(survey_copy, locs, chunksize=4))
    win = winners(listing)
    win_keys = {(l[0], l[1]) for l in win.values()}
    for r in rs:
        r["winner"] = (r["archive"], r["entry"]) in win_keys
        r["online"] = is_online(r["archive"])
    # effect names of the winning copies -> cutscene coverage
    eff: dict[str, set[str]] = {}
    for r in rs:
        if r["winner"] and r.get("effect_names") is not None:
            eff[r["entry"].rsplit("/", 1)[-1][:-4].lower()] = set(r["effect_names"])
    cut = cutscene_uses(set(eff)) if not args.only else {}
    resolved = 0
    for k, d in cut.get("pairs", {}).items():
        fl, fh = k.split("|")
        names = {joaat(x): x for x in eff.get(fl, ())}
        d["effect"] = names.get(int(fh, 16))
        resolved += d["effect"] is not None
    doc = {"copies": rs, "winners": win, "cutscenes": cut, "listing_errors": listing["errors"]}
    out_dir().mkdir(parents=True, exist_ok=True)
    (out_dir() / "survey.json").write_text(json.dumps(doc, indent=0, default=list))

    def line(label: str, sel: list[dict]) -> None:
        ok = sum(1 for r in sel if r["ok"])
        print(f"{label:34s} {ok:5d} / {len(sel):5d} pass ({100.0 * ok / max(1, len(sel)):.1f} %)")

    print(f"{len(rs)} copies of {len(win)} names, {time.time() - t0:.0f} s")
    line("all copies", rs)
    line("story copies", [r for r in rs if not r["online"]])
    line("story winners", [r for r in rs if r["winner"] and not r["online"]])
    sw = [r for r in rs if r["winner"] and not r["online"] and r["ok"]]
    tot = Counter()
    for r in sw:
        for k in ("textures", "drawables", "effects", "emitters", "particles", "events", "kfps", "keys"):
            tot[k] += r.get(k, 0)
    print("story winners:", dict(tot))
    beh = Counter()
    for r in sw:
        beh.update(r.get("behaviours", {}))
    print("behaviours:", dict(beh.most_common()))
    sh = Counter()
    for r in sw:
        sh.update(r.get("shaders", {}))
    print("shader templates:", dict(sh.most_common()))
    dr = Counter()
    for r in sw:
        dr.update(r.get("draw", {}))
    print("particle draw kinds:", dict(dr))
    unres = [(r["entry"], u) for r in sw for u in r.get("unresolved", [])]
    print(f"unresolved references in story winners: {len(unres)}")
    for e, u in unres[:20]:
        print("  ", e, u)
    if cut and "pairs" in cut:
        ncs = len(cut["cutscenes"])
        nobj = sum(d["objects"] for d in cut["pairs"].values())
        npl = sum(d["plays"] for d in cut["pairs"].values())
        robj = sum(d["objects"] for d in cut["pairs"].values() if d.get("effect"))
        print(f"cutscenes: {ncs} story cutscenes, {nobj} effect objects ({robj} resolve to an effect rule), "
              f"{npl} play events, {len(cut['pairs'])} distinct effects ({resolved} resolve)")
        for k, d in cut["pairs"].items():
            if not d.get("effect"):
                print("   unresolved cutscene effect", k, d["cutscenes"][:3])
    for r in rs:
        if not r["ok"]:
            print("FAIL", r["archive"], r["entry"], r.get("error") or r.get("warnings"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
