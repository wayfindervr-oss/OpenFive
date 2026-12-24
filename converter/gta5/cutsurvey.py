"""Survey of every cutscene in the install: parse coverage of the ``.cut`` files and their section clips.

    _tools\\py\\Scripts\\python.exe -m gta5.cutsurvey [--jobs N] [--only name ...] [--relist]

(run from ``converter/``.) Writes ``<cache>/cutscenes/listing.json`` (every ``.cut`` and every
``anim/cutscene`` YCD with its archive) and ``<cache>/cutscenes/survey.json`` (per cutscene: the winning
copy, objects and events by kind, sections and their clip lengths, which objects own which clips, the
checks below), then prints the summary. Derived from the player's files: cache only.

Checks per cutscene:

* the ``.cut`` decodes completely (every structure of its schema, every polymorphic object / event-args
  pointer, every array);
* every section dictionary ``<name>-<n>.ycd`` (n = 0..) parses, and every clip in it decodes (all
  tracks evaluated, every value finite);
* the section lengths add up to ``fTotalDuration`` (within one frame), and each section starts at a
  boundary of ``cameraCutList`` + ``sectionSplitList``;
* every clip belongs to an object of the file (``AnimStreamingBase`` = partial hash of the clip's base
  name), and the camera has a clip in every section.

"Story" cutscenes = the ones a story-mode script names (strings of the story set, gta5.ysc_survey) plus
every cutscene outside the Online DLC packs.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

import numpy as np  # noqa: E402

from .assets import _priority  # noqa: E402
from .cutfile import NAMES, CutFile, kind_of, name_objects, parse_cut  # noqa: E402
from .keys import load_keys  # noqa: E402
from .paths import cache_dir, gta5_dir  # noqa: E402
from .rpf import BinaryEntry, ResourceEntry, RpfArchive, find_install_rpfs  # noqa: E402

SECTION_RE = re.compile(r"^(.*)-(\d+)\.ycd$")
STORY_DLC = ("patchday", "spupgrade", "/patch")


def out_dir() -> Path:
    return cache_dir() / "cutscenes"


# --- listing --------------------------------------------------------------------------------------

def _list_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict[str, list] = {"cut": [], "ycd": [], "errors": []}

    def visit(a: RpfArchive) -> None:
        for e in a.files():
            ext = e.ext
            if isinstance(e, BinaryEntry) and ext == "rpf":
                try:
                    visit(a.open_nested(e))
                except Exception as ex:  # noqa: BLE001
                    out["errors"].append(f"{a.path}/{a.entry_path(e)}: {ex}")
                continue
            if ext == "cut":
                out["cut"].append([a.path, a.entry_path(e), e.stored_size])
            elif ext == "ycd" and "/anim/cutscene" in f"/{a.path}".lower():
                out["ycd"].append([a.path, a.entry_path(e), e.stored_size])

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception as ex:  # noqa: BLE001
        out["errors"].append(f"{rel}: {ex}")
    return out


def build_listing(jobs: int) -> dict:
    root = gta5_dir()
    rpfs = sorted((str(p) for p in find_install_rpfs(root)), key=lambda p: -os.path.getsize(p))
    total: dict[str, list] = {"cut": [], "ycd": [], "errors": []}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_list_top, rpfs, [str(root)] * len(rpfs)):
            for k, v in part.items():
                total[k].extend(v)
    return total


def load_listing(jobs: int, rebuild: bool = False) -> dict:
    p = out_dir() / "listing.json"
    if p.is_file() and not rebuild:
        return json.loads(p.read_text())
    doc = build_listing(jobs)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(doc))
    return doc


def _winner(locs: list[list]) -> list:
    return min(locs, key=lambda l: (_priority(l[0]), l[0]))


def index(listing: dict) -> tuple[dict[str, list], dict[str, dict[int, list]], dict[str, list[list]]]:
    """cut name -> winning [archive, entry]; cut name -> section -> its dictionary; cut name -> every copy.

    A section dictionary comes from the winning ``.cut``'s own archive when that archive has it (a patch
    pack re-exporting a cutscene re-exports its sections, possibly split differently: bs_2b_int's
    patchday3ng copy has 4 sections, the base archive's older export 7), else from the winning copy."""
    cuts: dict[str, list[list]] = defaultdict(list)
    for a, e, s in listing["cut"]:
        cuts[e.rsplit("/", 1)[-1][:-4].lower()].append([a, e, s])
    secs: dict[str, dict[int, list[list]]] = defaultdict(lambda: defaultdict(list))
    for a, e, s in listing["ycd"]:
        m = SECTION_RE.match(e.rsplit("/", 1)[-1].lower())
        if m:
            secs[m.group(1)][int(m.group(2))].append([a, e, s])
    win = {n: _winner(v) for n, v in cuts.items()}
    swin: dict[str, dict[int, list]] = {}
    for n, d in secs.items():
        own = win.get(n, [None])[0]
        swin[n] = {i: next((l for l in v if l[0] == own), None) or _winner(v) for i, v in d.items()}
    return win, swin, cuts


def is_online(archive: str) -> bool:
    a = archive.lower()
    return "dlcpacks" in a and not any(k in a for k in STORY_DLC)


# --- one cutscene ----------------------------------------------------------------------------------

def _clip_ok(clip) -> tuple[bool, str]:
    for ref in clip.anims:
        a = ref.animation
        if a is None:
            return False, "clip without animation"
        for i in range(len(a.bone_ids)):
            v = a.evaluate(i, normalize=False)
            if len(v) != a.frames or not np.isfinite(v).all():
                return False, f"track {i} not finite / short"
    return True, ""


def survey_cut(job: tuple[str, list, dict[int, list]]) -> dict:
    from .assets import ArchiveCache
    from .ycd import parse_ycd

    name, loc, sections = job
    r: dict = {"name": name, "cut": loc[:2], "ok": False}
    ac = ArchiveCache()
    try:
        cf: CutFile = parse_cut(bytes(ac.read((loc[0], loc[1]))), name)
    except Exception as ex:  # noqa: BLE001
        r["error"] = f"cut: {type(ex).__name__}: {ex}"
        ac.close()
        return r
    r["duration"] = cf.duration
    r["objects"] = dict(Counter(o.kind for o in cf.objects.values()))
    r["events"] = len(cf.events)
    r["load_events"] = len(cf.load_events)
    r["concat"] = len(cf.concat)
    r["camera_cuts"] = len(cf.camera_cuts)
    ev: dict[str, Counter] = defaultdict(Counter)
    for e in cf.events + cf.load_events:
        o = cf.objects.get(e.object_id)
        ev[str(e.id)][f"{o.kind if o else '-'}|{kind_of(e.args['_type']) if e.args else '-'}"] += 1
    r["event_kinds"] = {k: dict(v) for k, v in ev.items()}
    # unnamed schema fields: the raw dicts keep "0x..." keys for them
    unk: set[str] = set()

    def walk(v, owner: str) -> None:
        if isinstance(v, dict):
            t = v.get("_type", owner)
            for k, x in v.items():
                if k.startswith("0x"):
                    unk.add(f"{t}.{k}")
                walk(x, t)
        elif isinstance(v, list):
            for x in v:
                walk(x, owner)

    walk(cf.raw, "root")
    r["unnamed_fields"] = sorted(unk)
    # sections
    errs: list[str] = []
    lens: list[float] = []
    clip_names: list[str] = []
    cam_missing = 0
    tracks: Counter = Counter()
    n_clips = 0
    # sections 0, 1, ... until they cover the clip range [iRangeStart, iRangeEnd] (30 fps); archives keep
    # stale dictionaries of older exports past that (mic_4_int: 31 used of 232, pap_2_mcs_1: 3 empty ones)
    need = cf.clip_end()
    for i in sorted(sections):
        if i != len(lens):
            errs.append(f"section {len(lens)} missing")
            break
        if lens and sum(lens) >= need - 0.5 / 30.0:
            r["unused_sections"] = len(sections) - i
            break
        sl = sections[i]
        try:
            cd = parse_ycd(ac.read((sl[0], sl[1])))
        except Exception as ex:  # noqa: BLE001
            errs.append(f"section {i}: {type(ex).__name__}: {ex}")
            lens.append(0.0)
            continue
        ln = 0.0
        has_cam = False
        for c in cd.clips.values():
            n_clips += 1
            ok, why = _clip_ok(c)
            if not ok:
                errs.append(f"section {i} clip {c.short_name}: {why}")
            ln = max(ln, float(c.duration or (c.anims[0].end - c.anims[0].start if c.anims else 0.0)))
            clip_names.append(c.short_name)
            if c.short_name.startswith("exportcamera"):
                has_cam = True
            for ref in c.anims:
                if ref.animation is not None:
                    for b in ref.animation.bone_ids:
                        tracks[b.track] += 1
        cam_missing += 0 if has_cam else 1
        lens.append(ln)
    ac.close()
    r["sections"] = len(lens)
    r["section_lengths"] = [round(x, 4) for x in lens]
    r["clips"] = n_clips
    r["tracks"] = {str(k): v for k, v in sorted(tracks.items())}
    named = name_objects(cf, sorted(set(clip_names)))
    bases = {o.name for o in cf.objects.values() if o.name}
    orphan = sorted({c.rsplit("-", 1)[0] for c in clip_names}
                    - {b for b in bases} - {b + "_dual" for b in bases})
    r["named_objects"] = named
    r["orphan_clips"] = orphan
    animated = [o for o in cf.objects.values() if o.anim_base]
    r["animated_objects"] = len(animated)
    r["animated_without_clip"] = sorted(f"{o.kind}:{o.id}" for o in animated if not o.name)
    total = sum(lens)
    r["sections_total"] = round(total, 4)
    r["clip_range"] = [round(cf.clip_start(), 4), round(need, 4)]
    if lens and abs(total - need) > 1.5 / 30.0:
        errs.append(f"sections add up to {total:.3f} s, the clip range ends at {need:.3f}")
    starts = np.cumsum([0.0] + lens[:-1]) if lens else np.zeros(0)
    bounds = np.array(cf.section_bounds()) + cf.clip_start()
    off = [float(np.min(np.abs(bounds - s))) for s in starts] if len(bounds) else []
    r["section_start_max_off"] = round(max(off), 4) if off else 0.0
    if not lens:
        errs.append("no section dictionaries")
    if cam_missing:
        errs.append(f"camera clip missing in {cam_missing} sections")
    r["errors"] = errs
    r["ok"] = not errs
    return r


# --- main --------------------------------------------------------------------------------------------

def story_names(all_cuts: set[str]) -> set[str]:
    p = cache_dir() / "ysc" / "survey.json"
    if not p.is_file():
        return set()
    doc = json.loads(p.read_text(encoding="utf-8"))
    story = set(doc.get("story", []))
    out: set[str] = set()
    for n in story:
        for s in doc["scripts"].get(n, {}).get("strings", {}):
            sl = s.lower()
            if sl in all_cuts:
                out.add(sl)
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--jobs", type=int, default=max(1, min(8, (os.cpu_count() or 2) - 1)))
    ap.add_argument("--only", nargs="*", default=None)
    ap.add_argument("--relist", action="store_true")
    a = ap.parse_args()
    t0 = time.time()
    listing = load_listing(a.jobs, a.relist)
    win, swin, copies = index(listing)
    print(f"listing: {len(listing['cut'])} .cut copies ({len(win)} names), {len(listing['ycd'])} cutscene ycd, "
          f"{len(listing['errors'])} archive errors ({time.time() - t0:.0f}s)")
    names = sorted(win) if not a.only else [n.lower() for n in a.only]
    named_story = story_names(set(win))
    jobs = [(n, win[n], swin.get(n, {})) for n in names]
    results: dict[str, dict] = {}
    with ProcessPoolExecutor(max_workers=a.jobs) as ex:
        for r in ex.map(survey_cut, jobs, chunksize=2):
            results[r["name"]] = r
    for n, r in results.items():
        r["online"] = is_online(r["cut"][0])
        r["story"] = (n in named_story) or not r["online"]
        r["script_named"] = n in named_story
        r["copies"] = len(copies.get(n, []))
    od = out_dir()
    od.mkdir(parents=True, exist_ok=True)
    if not a.only:
        (od / "survey.json").write_text(json.dumps({"cutscenes": results}, indent=0))
    summary(results)
    print(f"{time.time() - t0:.0f}s -> {od / 'survey.json'}")


def summary(results: dict[str, dict]) -> None:
    def line(label: str, rs: list[dict]) -> None:
        ok = sum(1 for r in rs if r["ok"])
        secs = sum(r.get("sections", 0) for r in rs)
        clips = sum(r.get("clips", 0) for r in rs)
        dur = sum(r.get("duration", 0.0) for r in rs)
        print(f"{label}: {ok}/{len(rs)} cutscenes pass ({100.0 * ok / max(1, len(rs)):.1f} %), {secs} sections, "
              f"{clips} clips, {dur / 3600:.2f} h")

    rs = list(results.values())
    line("all", rs)
    line("story", [r for r in rs if r["story"]])
    line("story (named by a story script)", [r for r in rs if r["script_named"]])
    bad = [r for r in rs if not r["ok"]]
    why = Counter((r.get("error") or (r["errors"][0] if r.get("errors") else "?")).split(":")[0][:60] for r in bad)
    for k, v in why.most_common(15):
        print(f"  fail {v}: {k}")
    for r in [r for r in bad if r["story"]][:25]:
        print("  story fail:", r["name"], r.get("error") or r["errors"][:2])
    unk = Counter(f for r in rs for f in r.get("unnamed_fields", []))
    print(f"unnamed schema fields: {len(unk)}")
    ev: dict[str, Counter] = defaultdict(Counter)
    for r in rs:
        for k, v in r.get("event_kinds", {}).items():
            for kk, n in v.items():
                ev[k][kk] += n
    print("event ids (object kind | args kind):")
    for k in sorted(ev, key=int):
        print(f"  {k:>4}: " + ", ".join(f"{kk} {n}" for kk, n in ev[k].most_common(4)))
    orphans = sum(len(r.get("orphan_clips", [])) for r in rs)
    noclip = sum(len(r.get("animated_without_clip", [])) for r in rs)
    print(f"clips without an object: {orphans}; animated objects without clips: {noclip}")


if __name__ == "__main__":
    main()
