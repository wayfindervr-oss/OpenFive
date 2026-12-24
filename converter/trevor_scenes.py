"""Trevor's switch scenes: what they ask for, and what the story pack lacks (FORMATS "Trevor switch scenes 10-27").

Round 16's sweep (timetable_assets.py) ran Michael's and Franklin's switch scenes only: Trevor was not unlocked in
the save it started from. Free roam's Character switching mode makes him switchable, so each of his scenes can be
played headless (scripts/switch/tests/sweep_trevor_scenes.gd: the switch to Trevor lands in scene N, requests read
as loaded so the scene goes on to its later ones) and every model, clip dictionary and recording it asks for listed.

    _tools\\py\\Scripts\\python.exe converter\\trevor_scenes.py sweep [--scenes 231-317] [--jobs 6] [--force]
    _tools\\py\\Scripts\\python.exe converter\\trevor_scenes.py merge [--base build\\story_assets_r16_union.json]

* ``sweep``: one headless Godot run per scene -> build/tt_sweep_trevor/scene_<n>.json (kept: re-runs skip them);
* ``merge``: the runs' union, plus the scene scripts' own static lists (STATIC_SCRIPTS, FAMILY_SCRIPTS);
  ``build/tt_trevor_static_gaps.json`` (those not exported yet); ``build/tt_trevor_gaps.json`` ({"gaps": ...}: what gamedata does not have at all, the
  shape ``export_mission.py --from-dump`` exports); ``build/story_assets_trevor_scenes.json`` (a pack_story asset
  list: the exported names the scenes asked for + the gaps' names); ``build/story_assets_r17_union.json`` (--base +
  that list: the next pack_story run's ``--assets``); and what --base lacks, with the bytes pack_story would add
  (source files as pack_story packs them, textures by their ETC2 import).

Names only (no game content); everything it writes lives in the gitignored build/.
"""

from __future__ import annotations

import argparse
import json
import re
import struct
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT, godot_exe  # noqa: E402

GODOT = godot_exe()
SWEEP = "res://scripts/switch/tests/sweep_trevor_scenes.gd"
KINDS = ("peds", "props", "vehicles", "anims", "recordings")
## the scripts Trevor's scenes start (seen in the sweep): their own ped models, clip dictionaries and recordings
## (gta5.ysc_assets' cache), for the requests a headless run's window misses (round 16 added player_timetable_scene's
## the same way); their props and vehicles come from shared library tables (every vehicle of the game) and are left out
STATIC_SCRIPTS = ["player_scene_t_insult", "player_scene_t_bbfight", "player_scene_t_park", "player_scene_t_chasecar",
                  "player_scene_t_tie"]
## Trevor's households' ambient scenes (family_scene_t0 / t1 carry every family's clip table): only their own
## dictionaries (Floyd's, Ron's, Patricia's, Trevor's)
FAMILY_SCRIPTS = ["family_scene_t0", "family_scene_t1"]
FAMILY_DICTS = re.compile(r"^timetable@(floyd|ron|patricia|trevor)@")
GAP_KINDS = {"ped models": "peds", "prop models": "props", "vehicle models": "vehicles", "clip dictionaries": "anims",
             "vehicle recordings": "recordings"}


def scene_range(spec: str) -> list[int]:
    out: list[int] = []
    for part in spec.split(","):
        a, _, b = part.partition("-")
        out += list(range(int(a), int(b or a) + 1))
    return out


def run_one(n: int, out_dir: Path, project: Path, godot: Path = GODOT) -> str:
    out = out_dir / f"scene_{n}.json"
    try:
        r = subprocess.run([str(godot), "--headless", "--path", str(project), "--script", SWEEP, "--",
                            f"--scene={n}", f"--out={out.as_posix()}"], capture_output=True, text=True, errors="replace",
                           timeout=900)
    except subprocess.TimeoutExpired:
        return f"[sweep] scene {n}: no result (the run took over 900 s)"
    lines = [ln for ln in r.stdout.splitlines() if ln.startswith("[sweep] scene")]
    return lines[-1] if lines else f"[sweep] scene {n}: no result (exit {r.returncode})"


def merge_runs(docs: list[dict]) -> tuple[dict[str, set[str]], dict[str, int]]:
    """The runs' union: kind -> names, and the gaps (counts added)."""
    names: dict[str, set[str]] = {k: set() for k in KINDS}
    gaps: dict[str, int] = {}
    for d in docs:
        for k in KINDS:
            names[k].update(str(v) for v in d.get(k, []))
        for g, c in d.get("gaps", {}).items():
            gaps[g] = gaps.get(g, 0) + int(c)
    return names, gaps


def with_gaps(names: dict[str, set[str]], located: dict) -> dict[str, list[str]]:
    """The names + the gaps the install names (export_mission.gap_assets' shape), sorted."""
    out = {k: set(v) for k, v in names.items()}
    for kind, found in located.items():
        if kind in GAP_KINDS:
            out[GAP_KINDS[kind]].update(n for n, loc in found.items() if loc)
    return {k: sorted(v) for k, v in out.items()}


def static_extras(cache: Path) -> dict[str, set[str]]:
    """The scene scripts' own static assets (STATIC_SCRIPTS, FAMILY_SCRIPTS; located in the install only)."""
    out: dict[str, set[str]] = {k: set() for k in KINDS}
    for s in STATIC_SCRIPTS + FAMILY_SCRIPTS:
        p = cache / "ysc" / f"assets_{s}.json"
        if not p.is_file():
            raise SystemExit(f"{p} missing: run python -m gta5.ysc_assets {' '.join(STATIC_SCRIPTS + FAMILY_SCRIPTS)}")
        d = json.loads(p.read_text(encoding="utf-8"))
        dicts = {n for n, loc in d.get("clip dictionaries", {}).items() if loc and n != "null"}
        if s in FAMILY_SCRIPTS:
            out["anims"].update(n for n in dicts if FAMILY_DICTS.match(n))
            continue
        out["anims"].update(dicts)
        out["peds"].update(n for n, loc in d.get("ped models", {}).items() if loc and n != "weapon_unarmed")
        out["recordings"].update(n for n, loc in d.get("vehicle recordings", {}).items() if loc)
    return out


def as_gaps(names: dict[str, set[str]], project: Path) -> dict[str, int]:
    """Names gamedata does not have yet, as gap keys (export_mission.py --from-dump exports them)."""
    from gta5.hashes import joaat
    g = project / "gamedata"
    out: dict[str, int] = {}
    for n in names.get("peds", set()):
        if not (g / "peds" / n).is_dir():
            out["model: 0x%08X" % joaat(n)] = 1
    for n in names.get("anims", set()):
        if not (g / "anims" / n).is_dir():
            out["clip dictionary: " + n] = 1
    for n in names.get("recordings", set()):
        if not (g / "recordings" / f"{n}.json").is_file():
            out["vehicle recording: " + n] = 1
    return out


def pck_paths(path: Path) -> list[str]:
    """A Godot 4 PCK's file list (its directory: at the header's dir offset from pack format 3 on)."""
    with path.open("rb") as f:
        h = f.read(40)
        if h[:4] != b"GDPC":
            raise SystemExit(f"{path}: not a Godot pack")
        if struct.unpack("<I", h[4:8])[0] >= 3:
            f.seek(struct.unpack("<Q", h[32:40])[0])
        else:
            f.seek(4 + 4 * 4 + 4 + 8 + 16 * 4)
        out = []
        for _ in range(struct.unpack("<I", f.read(4))[0]):
            n = struct.unpack("<I", f.read(4))[0]
            out.append(f.read(n).rstrip(b"\0").decode("utf-8", "replace").removeprefix("res://"))
            f.read(8 + 8 + 16 + 4)
        return out


def in_packs(add: dict[str, list[str]], paths: set[str]) -> dict[str, list[str]]:
    """The names another mounted pack already carries (its gamedata/<kind>/<name>/... or the prop's glb)."""
    dirs = {p.rsplit("/", 2)[0] for p in paths} | {p.rsplit("/", 1)[0] for p in paths}
    out: dict[str, list[str]] = {k: [] for k in KINDS}
    for k, sub in (("peds", "peds"), ("vehicles", "vehicles"), ("anims", "anims")):
        out[k] = [n for n in add.get(k, []) if f"gamedata/{sub}/{n}" in dirs]
    out["props"] = [n for n in add.get("props", []) if f"gamedata/props/{n}.glb" in paths]
    out["recordings"] = [n for n in add.get("recordings", []) if f"gamedata/recordings/{n}.json" in paths]
    return out


def lacking(doc: dict[str, list[str]], base: dict) -> dict[str, list[str]]:
    return {k: sorted(set(doc.get(k, [])) - set(base.get(k, []))) for k in KINDS}


def union(base: dict, doc: dict[str, list[str]]) -> dict:
    out = dict(base)
    for k in KINDS:
        out[k] = sorted(set(base.get(k, [])) | set(doc.get(k, [])))
    return out


def _imported_bytes(imp: Path, project: Path) -> int:
    """A texture's .import + its ETC2 variant (pack_story's _imported)."""
    txt = imp.read_text(encoding="utf-8", errors="replace")
    path = ""
    for ln in txt.splitlines():
        if ln.startswith("path.etc2="):
            path = ln.split("=", 1)[1].strip().strip('"')
            break
        if ln.startswith("path=") and not path:
            path = ln.split("=", 1)[1].strip().strip('"')
    p = project / path.replace("res://", "") if path else None
    return imp.stat().st_size + (p.stat().st_size if p is not None and p.is_file() else 0)


def _dir_bytes(d: Path, project: Path) -> int:
    n = 0
    for p in d.rglob("*"):
        if not p.is_file() or p.name.endswith((".uid", ".glb.import")) or p.name == ".gdignore":
            continue
        n += _imported_bytes(p, project) if p.name.endswith(".import") else p.stat().st_size
    return n


def pack_bytes(add: dict[str, list[str]], project: Path) -> tuple[int, list[str]]:
    """What pack_story would add for these names, and the names gamedata does not have (export them first)."""
    g = project / "gamedata"
    total = 0
    absent: list[str] = []
    for kind, sub in (("anims", "anims"), ("peds", "peds"), ("vehicles", "vehicles")):
        for n in add.get(kind, []):
            d = g / sub / n
            if d.is_dir():
                total += _dir_bytes(d, project)
            else:
                absent.append(f"{kind}/{n}")
    props = g / "props"
    files = sorted(p.name for p in props.iterdir()) if props.is_dir() else []
    for n in add.get("props", []):
        hit = False
        for fn in files:
            if fn == n + ".glb" or (fn.startswith(n + "_") and fn.endswith(".png")):
                total += (props / fn).stat().st_size
                hit = hit or fn.endswith(".glb")
            elif fn.startswith(n + "_") and fn.endswith(".png.import"):
                total += _imported_bytes(props / fn, project)
        if not hit:
            absent.append(f"props/{n}")
    for n in add.get("recordings", []):
        p = g / "recordings" / f"{n}.json"
        if p.is_file():
            total += p.stat().st_size
        else:
            absent.append(f"recordings/{n}")
    return total, absent


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["sweep", "merge"])
    ap.add_argument("--scenes", default="231-317")
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--godot", default=str(GODOT), help="the headless Godot (a worktree: the main checkout's _tools)")
    ap.add_argument("--project", default=str(REPO_ROOT), help="the Godot project the sweep runs (a checkout with gamedata)")
    ap.add_argument("--build", default=str(REPO_ROOT / "build"))
    ap.add_argument("--mounted", default="questcity_population.pck,questcity_population_delta.pck",
                    help="headset packs (in --build) mounted beside the story pack: names they carry are not added again")
    ap.add_argument("--base", default="", help="the current story list (default: <build>/story_assets_r16_union.json)")
    a = ap.parse_args()
    build = Path(a.build)
    out_dir = build / "tt_sweep_trevor"
    out_dir.mkdir(parents=True, exist_ok=True)
    project = Path(a.project)
    if a.what == "sweep":
        todo = [n for n in scene_range(a.scenes) if a.force or not (out_dir / f"scene_{n}.json").is_file()]
        with ThreadPoolExecutor(max_workers=a.jobs) as ex:
            for line in ex.map(lambda n: run_one(n, out_dir, project, Path(a.godot)), todo):
                print(line, flush=True)
        return
    docs = [json.loads(p.read_text(encoding="utf-8")) for p in sorted(out_dir.glob("scene_*.json"))]
    names, gaps = merge_runs(docs)
    gaps = {k: v for k, v in gaps.items() if k.split(": ")[0] in ("model", "clip dictionary", "vehicle recording")}
    gaps_path = build / "tt_trevor_gaps.json"
    gaps_path.write_text(json.dumps({"gaps": gaps}, indent=1))
    from export_mission import gap_assets  # noqa: E402 (the install's index: names and locations)

    from gta5.paths import cache_dir  # noqa: E402

    extras = static_extras(cache_dir())
    extra_gaps = as_gaps(extras, project)
    extra_path = build / "tt_trevor_static_gaps.json"
    extra_path.write_text(json.dumps({"gaps": extra_gaps}, indent=1))
    print(f"static extras ({', '.join(STATIC_SCRIPTS + FAMILY_SCRIPTS)}): "
          + ", ".join(f"{k} {len(v)}" for k, v in extras.items()) + f"; {len(extra_gaps)} not exported -> {extra_path}")
    for k in KINDS:
        names[k] |= extras[k]
    located = gap_assets([str(gaps_path)])
    doc = with_gaps(names, located)
    (build / "story_assets_trevor_scenes.json").write_text(json.dumps(doc, indent="\t"))
    base_path = Path(a.base) if a.base else build / "story_assets_r16_union.json"
    base = json.loads(base_path.read_text(encoding="utf-8"))
    add = lacking(doc, base)
    paths: set[str] = set()
    for m in (x for x in a.mounted.split(",") if x):
        if (build / m).is_file():
            paths |= set(pck_paths(build / m))
    have = in_packs(add, paths)
    print(f"already in {a.mounted}: " + ", ".join(f"{k} {len(v)}" for k, v in have.items()))
    add = {k: [n for n in v if n not in have[k]] for k, v in add.items()}
    (build / "story_assets_r17_union.json").write_text(json.dumps(union(base, add), indent="\t"))
    size, absent = pack_bytes(add, project)
    for k in KINDS:
        print(f"  adds {k}: {len(add[k])}, {pack_bytes({k: add[k]}, project)[0] / 1048576.0:.1f} MB")
    stuck = [d["scene"] for d in docs if d.get("ran") and not d.get("ended")]
    never = [d["scene"] for d in docs if not d.get("ran")]
    print(f"{len(docs)} runs: ran {sum(1 for d in docs if d.get('ran'))}, ended {sum(1 for d in docs if d.get('ended'))}, "
          f"stuck {stuck}, never started {never}")
    print(f"{len(gaps)} gaps -> {gaps_path}; asked for: " + ", ".join(f"{k} {len(v)}" for k, v in doc.items()))
    print(f"lacking in {base_path.name}: " + ", ".join(f"{k} {len(v)}" for k, v in add.items()))
    for k, v in add.items():
        if v:
            print(f"  {k}: {v}")
    print(f"pack_story would add {size / 1048576.0:.1f} MB; not in gamedata yet ({len(absent)}): {absent}")


if __name__ == "__main__":
    main()
