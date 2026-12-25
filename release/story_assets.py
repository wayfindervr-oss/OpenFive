"""The story pack's asset lists, built statically from the player's install (docs/RELEASE_DESIGN.md 5.6, Q5).

Replaces the development flow's scripted mission runs (``run_scripted_story.gd`` -> ``build/story_assets_<plan>.json``)
with lists computed from the scripts themselves, so a fresh checkout reproduces the story pack with no hand steps and
no list derived from game data is ever shipped:

    {py} release/story_assets.py scripts   # build/story_scripts.txt: the story set (gta5.ysc_survey), one per line
    {py} release/story_assets.py lists     # per script: gta5.ysc_assets + gta5.ysc_requests -> the runtime list
                                           # (export_mission.runtime_assets); their union ->
                                           #   build/story_assets_release.json      (pack_story.gd --assets=)
                                           #   {cache}/release/cutscene_names.txt   (gta5.cutexport @args:)
                                           #   {cache}/release/vehicle_models.txt   (vehicles.py export --models @list:)
    {py} release/story_assets.py export    # exports the union: peds, clip dictionaries, vehicle recordings, props,
                                           # and the waypoint routes every story-set script names

``--scope story-set`` (default) covers every script of the story set: the flow's missions, the strangers and freaks,
the odd jobs, random events and the ambient scripts. ``--scope flow`` covers the flow table's missions only
(build/flow_table.json, from scripts/script_vm/tests/flow_dump.gd). Everything written is derived from the player's
own files and stays in the gitignored build/, gamedata/ and cache folders.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
import traceback
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "converter"))

from gta5.paths import cache_dir  # noqa: E402

PLAYERS = ["player_zero", "player_one", "player_two"]
OUT_JSON = REPO / "build" / "story_assets_release.json"
OUT_SCRIPTS = REPO / "build" / "story_scripts.txt"


def release_cache() -> Path:
    p = cache_dir() / "release"
    p.mkdir(parents=True, exist_ok=True)
    return p


def story_set() -> list[str]:
    p = cache_dir() / "ysc" / "survey.json"
    if not p.is_file():
        raise SystemExit(f"{p} missing: run python -m gta5.ysc_survey (pipeline step surveys_m)")
    story = json.loads(p.read_text(encoding="utf-8")).get("story", [])
    if not story:
        raise SystemExit(f"{p} has no story set (startup not parsed?)")
    return sorted(story)


def flow_missions() -> list[str]:
    import export_mission

    return export_mission.mission_scripts("story")


def scope_scripts(scope: str) -> list[str]:
    if scope == "flow":
        return flow_missions()
    return story_set()


def union_lists(per_script: dict[str, dict]) -> dict[str, list[str]]:
    """Runtime lists (export_mission.runtime_assets' shape) -> pack_story.gd's keys. Names only; entries the install
    does not have (None) are dropped."""
    keys = {"ped models": "peds", "vehicle models": "vehicles", "prop models": "props", "vehicle recordings": "recordings",
            "cutscenes": "cutscenes", "clip dictionaries": "anims"}
    out: dict[str, set[str]] = {v: set() for v in keys.values()}
    for lists in per_script.values():
        for k, dst in keys.items():
            for name, loc in (lists.get(k) or {}).items():
                if loc:
                    out[dst].add(name.lower())
    out["peds"] -= set(PLAYERS)
    doc: dict[str, list[str]] = {k: sorted(v) for k, v in out.items()}
    doc["player_model"] = list(PLAYERS)
    return doc


# GTA Online's content stays out of the packs (user 12-23: the set was 166 GB, 110 expected). The story set's scripts name
# far more than the story uses: the job creator and controller scripts are reached from it, and the shops, the garage and
# the phone's websites hold tables of every model of every update. 887 of the install's vehicles were listed (45 GB), and
# 1,778 online props (8 GB: stunt tracks, arena pieces).
# STORY_DLC: the updates whose content story mode has too (sold on its websites / found in its garages: up to
# Ill-Gotten Gains part 2, 2015), and the returning players' content (spupgrade). patchday* packs patch other content.
STORY_DLC = frozenset(("spupgrade", "mpbeach", "mpvalentines", "mpbusiness", "mpbusiness2", "mphipster", "mpindependence",
                       "mppilot", "mplts", "mpchristmas2", "mpheist", "mpluxe", "mpluxe2"))
# scripts that name whole tables of content without the story needing it: naming by these alone keeps no online model
TABLE_SCRIPTS = frozenset(("public_mission_controller", "public_mission_creator", "creator", "maintransition", "sctv",
                           "celebrations", "standard_global_init", "director_mode", "shop_controller", "appinternet",
                           "wardrobe_sp", "main_persistent", "gunslinger_arcade", "road_arcade"))
_DLC = re.compile(r"(?:dlcpacks|dlc_patch)/([^/]+)/", re.I)


def is_online(archives) -> bool:
    """A model whose files come only from GTA Online updates (archive paths; "" / none: not known, kept)."""
    packs = {(m.group(1).lower() if (m := _DLC.search(a)) else "base") for a in archives if a}
    core = {p for p in packs if not p.startswith("patch")}   # (patchdayNng, patch2024_01 ...: fixes to other packs)
    return bool(core) and not core & (STORY_DLC | {"base"})


def cut_online(doc: dict[str, list[str]], per_script: dict[str, dict], archives) -> dict[str, list[str]]:
    """Takes the online-only models out of ``doc`` (vehicles by their origin; peds and props unless a script outside
    TABLE_SCRIPTS or a cutscene names them). ``archives(kind, name)`` -> the archives holding the model. -> what went."""
    keep: dict[str, set[str]] = {"peds": set(), "props": set()}
    for script, lists in per_script.items():
        cuts = {str(n).lower() for cm in (lists.get("cutscene models") or {}).values() for names in cm.values() for n in names}
        for kind, key in (("peds", "ped models"), ("props", "prop models")):
            keep[kind] |= {n.lower() for n in (lists.get(key) or {}) if script not in TABLE_SCRIPTS or n.lower() in cuts}
    gone: dict[str, list[str]] = {}
    for kind in ("vehicles", "peds", "props"):
        gone[kind] = [n for n in doc.get(kind, []) if n not in keep.get(kind, ()) and is_online(archives(kind, n))]
        drop = set(gone[kind])
        doc[kind] = [n for n in doc.get(kind, []) if n not in drop]
    return gone


def _archives(idx):
    exts = {"vehicles": ("yft",), "peds": ("ydd", "yft", "ymt"), "props": ("ydr", "yft", "ydd")}
    from gta5.hashes import joaat

    return lambda kind, name: [loc[0] for e in exts[kind] for loc in idx.files.get(e, {}).get(joaat(name), [])]


def parked_models() -> list[str]:
    """The explicit models of the active story-mode ymaps' car generators (the parked cars; carModel 0 = the zone's
    car groups, which the population exports itself)."""
    from gta5.assets import ArchiveCache
    from gta5 import popexport

    ac = ArchiveCache()
    names = popexport._vehicle_names(ac)
    out = set()
    for row in popexport.parked_for(ac, 0.0, 0.0, 20000.0):
        n = names.get(int(row[4]) & 0xFFFFFFFF, "") if row[4] else ""
        if n:
            out.add(n.lower())
    return sorted(out)


def train_models() -> list[str]:
    """The carriages of every train the game runs (trains.xml). Three came with an online update (freight2, freightcar2,
    freightcar3) and run in story mode; ``vehicles.py trains`` writes the make-up only, not the models."""
    from gta5 import trains
    from gta5.assets import ArchiveCache

    return sorted({k["model"] for c in trains.load(ArchiveCache())["configs"].values() for k in c["carriages"] if k["model"]})


def export_vehicles(doc: dict[str, list[str]], gone: dict[str, list[str]], parked: list[str], carriages: list[str]) -> list[str]:
    """The vehicles to convert; what they hold leaves ``gone`` (packs.json: pack_slim --drop online_cut.json)."""
    out = set(doc["vehicles"]) | set(parked) | set(carriages)
    gone["vehicles"] = [v for v in gone["vehicles"] if v not in out]
    return sorted(out)


def cmd_scripts(_a: argparse.Namespace) -> None:
    names = story_set()
    OUT_SCRIPTS.parent.mkdir(parents=True, exist_ok=True)
    OUT_SCRIPTS.write_text("\n".join(names) + "\n", encoding="utf-8")
    print(f"{len(names)} story-set scripts -> {OUT_SCRIPTS}")


# clip dictionaries the engine itself plays from gamedata/anims (scripts/chars/clip_dicts.gd), whatever the scripts name:
# a mission character's death (script_combat.gd DEATH_DICT: without it the dead one stayed on its feet; death_motion.gd)
# and the player's jump (player.gd JUMP_DICT). No script names them, so 0.1's first packs had neither (12-25).
ENGINE_ANIMS = ("dam_ko@shot", "move_jump")


def finish_lists(a: argparse.Namespace, per: dict[str, dict], idx) -> None:
    """The union of the scripts' lists without GTA Online's models -> story_assets_release.json and the converters' lists."""
    doc = union_lists(per)
    gone = {k: [] for k in ("vehicles", "peds", "props")} if a.online else cut_online(doc, per, _archives(idx))
    doc["anims"] = sorted(set(doc.get("anims", [])) | set(ENGINE_ANIMS))
    doc["_scope"] = [a.scope]
    rc = release_cache()
    vehicles = export_vehicles(doc, gone, parked_models() if not a.no_parked else [], train_models())
    (rc / "online_cut.json").write_text(json.dumps(gone, indent=1), encoding="utf-8")
    OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
    OUT_JSON.write_text(json.dumps(doc, indent=1), encoding="utf-8")
    (rc / "cutscene_names.txt").write_text("".join(c + "\n" for c in doc["cutscenes"]), encoding="utf-8")
    (rc / "vehicle_models.txt").write_text("".join(v + "\n" for v in vehicles), encoding="utf-8")
    for k, v in doc.items():
        print(f"  {k}: {len(v)}" + (f" ({len(gone[k])} GTA Online only: left out)" if gone.get(k) else ""))
    print(f"  vehicle_models.txt: {len(vehicles)}; cutscene_names.txt: {len(doc['cutscenes'])}")


def cmd_relist(a: argparse.Namespace) -> None:
    """The lists again from the per-script files ``lists`` left in {cache}/ysc (no script is analysed again)."""
    from gta5.assets import AssetIndex

    ydir = cache_dir() / "ysc"
    files = {s: ydir / f"assets_runtime_{s}.json" for s in scope_scripts(a.scope)}   # (export_mission.runtime_assets)
    per = {s: json.loads(p.read_text(encoding="utf-8")) for s, p in files.items() if p.is_file()}
    if not per:
        raise SystemExit(f"no assets_runtime_<script>.json in {ydir}: run release/story_assets.py lists")
    old = json.loads(OUT_JSON.read_text(encoding="utf-8")) if OUT_JSON.is_file() else {}
    finish_lists(a, per, AssetIndex.load_or_build())
    if old.get("waypoints"):   # (added by ``export``)
        doc = json.loads(OUT_JSON.read_text(encoding="utf-8"))
        doc["waypoints"] = old["waypoints"]
        OUT_JSON.write_text(json.dumps(doc, indent=1), encoding="utf-8")


def cmd_lists(a: argparse.Namespace) -> None:
    import export_mission
    from gta5.assets import AssetIndex
    from gta5.ysc_assets import FileIndex, classify
    from gta5.ysc_install import story_scripts
    from gta5.ysc_natives import NativeResolver
    from gta5.ysc_requests import analyse
    from gta5.ysc_strings import load as load_strings

    t0 = time.time()
    scripts = scope_scripts(a.scope)
    installed = story_scripts()
    idx = AssetIndex.load_or_build()
    strings = load_strings()
    fidx = FileIndex()
    resolver = NativeResolver.load()
    ydir = cache_dir() / "ysc"
    ydir.mkdir(parents=True, exist_ok=True)
    per: dict[str, dict] = {}
    failed: dict[str, str] = {}
    for i, s in enumerate(scripts):
        if s not in installed:
            failed[s] = "not installed"
            continue
        try:
            (ydir / f"assets_{s}.json").write_text(json.dumps(classify(s, idx, strings, fidx), indent=1), encoding="utf-8")
            r = analyse(installed[s].load(), resolver)
            allm = sorted({h for v in r["models"].values() for h in v})
            named = {f"0x{h:08X}": (strings.get(h) or [None])[0] for h in allm}
            (ydir / f"requests_{s}.json").write_text(json.dumps({
                "models": named, "recordings": [f"{st}{n:03d}" for n, st in r["recordings"]]}, indent=1), encoding="utf-8")
            per[s] = export_mission.runtime_assets(s)
        except Exception as e:  # one script's failure must not stop the set; it is reported and fails the step below
            failed[s] = f"{type(e).__name__}: {e}"
            traceback.print_exc()
        if (i + 1) % 25 == 0:
            print(f"  {i + 1}/{len(scripts)} scripts, {time.time() - t0:.0f} s", flush=True)
    finish_lists(a, per, idx)
    print(f"{len(per)}/{len(scripts)} scripts listed ({len(failed)} failed) in {time.time() - t0:.0f} s -> {OUT_JSON}")
    rc = release_cache()
    (rc / "story_lists_report.json").write_text(json.dumps({"scope": a.scope, "scripts": len(scripts), "listed": len(per),
                                                            "failed": failed}, indent=1), encoding="utf-8")
    hard = {s: m for s, m in failed.items() if m != "not installed"}
    if hard and len(hard) > a.max_failures:
        raise SystemExit(f"{len(hard)} scripts failed (more than --max-failures {a.max_failures}): {sorted(hard)[:20]}")


def cmd_export(a: argparse.Namespace) -> None:
    import export_mission

    if not OUT_JSON.is_file():
        raise SystemExit(f"{OUT_JSON} missing: run release/story_assets.py lists")
    doc = json.loads(OUT_JSON.read_text(encoding="utf-8"))
    from gta5.ysc_assets import FileIndex

    fidx = FileIndex()
    t0 = time.time()
    only = set(a.only.split(","))
    if "peds" in only:
        models = list(PLAYERS) + [m for m in doc.get("peds", []) if m not in PLAYERS and m != "weapon_unarmed"]
        print(f"peds ({len(models)})", flush=True)
        # every drawable of the three players: the missions, shops and switch scenes dress them in many outfits, and no step
        # of the release records which (12-23: only the default outfit was exported; Trevor's prologue mask and jacket were missing)
        export_mission.export_peds(models, {}, True)
    if "clips" in only:
        dicts = {d: fidx.locate("ycd", d) for d in doc.get("anims", [])}
        print(f"clip dictionaries ({len(dicts)})", flush=True)
        export_mission.export_clips(dicts)
    if "recordings" in only:
        recs = {r: fidx.locate("yvr", r) for r in doc.get("recordings", [])}
        print(f"vehicle recordings ({len(recs)})", flush=True)
        export_mission.export_recordings(recs)
    if "props" in only:
        print(f"prop models ({len(doc.get('props', []))})", flush=True)
        export_mission.export_props(sorted(doc.get("props", [])))
    if "vehicles" in only:
        # normally done by the vehicles step from vehicle_models.txt; here only what it does not have yet
        vdir = REPO / "gamedata" / "vehicles"
        todo = [m for m in doc.get("vehicles", []) if not (vdir / m / "vehicle.json").is_file()]
        if todo:
            print(f"vehicle models not yet exported ({len(todo)})", flush=True)
            export_mission.export_vehicles(sorted(todo))
    if "waypoints" in only:
        scripts = story_set() if a.scope == "story-set" else flow_missions()
        print(f"waypoint routes of {len(scripts)} scripts", flush=True)
        routes = export_mission.export_waypoints(scripts)
        doc["waypoints"] = sorted(set(doc.get("waypoints", [])) | set(routes))
        OUT_JSON.write_text(json.dumps(doc, indent=1), encoding="utf-8")
    print(f"done in {time.time() - t0:.0f} s")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("scripts")
    lp = sub.add_parser("lists")
    rp = sub.add_parser("relist")
    for p in (lp, rp):
        p.add_argument("--scope", choices=["story-set", "flow"], default="story-set")
        p.add_argument("--online", action="store_true", help="keep GTA Online's models (the 12-22 lists)")
    rp.add_argument("--no-parked", action="store_true")
    lp.add_argument("--no-parked", action="store_true", help="leave the car generators' models out of vehicle_models.txt")
    lp.add_argument("--max-failures", type=int, default=10)
    ep = sub.add_parser("export")
    ep.add_argument("--scope", choices=["story-set", "flow"], default="story-set")
    ep.add_argument("--only", default="peds,clips,recordings,props,vehicles,waypoints")
    a = ap.parse_args()
    {"scripts": cmd_scripts, "lists": cmd_lists, "relist": cmd_relist, "export": cmd_export}[a.cmd](a)


if __name__ == "__main__":
    main()
