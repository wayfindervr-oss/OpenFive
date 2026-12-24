"""Exports what a mission script streams: ped models, clip dictionaries,
vehicle recordings, prop and vehicle models (roadmap steps 3, 4 and 9).

    _tools\\py\\Scripts\\python.exe -m gta5.ysc_assets prologue1        # the asset list (cache)
    _tools\\py\\Scripts\\python.exe converter\\export_mission.py prologue1 [--only peds,clips,recordings,props,vehicles]
        [--variations <json>] [--all-player-components]

* peds -> ``gamedata/peds/<model>/`` (gta5/pedexport.py; ScriptHost streams
  them by name: REQUEST_MODEL / HAS_MODEL_LOADED / CREATE_PED);
* clip dictionaries -> ``gamedata/anims/`` (gta5/missionclips.py; every clip
  of each dictionary, with root motion);
* vehicle recordings -> ``gamedata/recordings/<set><nnn>.json``
  (gta5/yvr.py; START_PLAYBACK_RECORDED_VEHICLE);
* waypoint recordings -> ``gamedata/waypoints/<name>.json`` (gta5/ywr.py;
  REQUEST_WAYPOINT_RECORDING, TASK_FOLLOW_WAYPOINT_RECORDING): every route whose
  name is a string of the script. ``story`` as the script name with
  ``--only waypoints`` exports the routes of every mission in the flow table;
* prop models -> ``gamedata/props/<model>.glb`` (CREATE_OBJECT, scene anchors);
* vehicle models -> ``gamedata/vehicles`` (the vehicle exporter).

``--variations``: a JSON ``{model: {component: [drawable, ...]}}`` of the
drawables the mission sets on the players (ScriptHost.variation_log, written
by ``run_story.gd --dump=``); players otherwise get their default outfit.
Everything written is derived from the player's files and stays in the
gitignored ``gamedata/``.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT, cache_dir  # noqa: E402



def _assets(script: str) -> dict:
    p = cache_dir() / "ysc" / f"assets_{script}.json"
    if not p.is_file():
        raise SystemExit(f"{p} missing: run python -m gta5.ysc_assets {script}")
    return json.loads(p.read_text(encoding="utf-8"))


def runtime_assets(script: str) -> dict:
    """The static list (ysc_assets) narrowed to what the script can request (ysc_requests: model and
    recording arguments traced to request natives) plus its cutscenes' models (gta5/cutfile.py),
    in the same shape as assets_<script>.json -> assets_runtime_<script>.json."""
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.cutfile import cut_models
    from gta5.ysc_strings import load as load_strings
    from gta5.hashes import joaat
    from gta5.ysc_assets import FileIndex

    static = _assets(script)
    rp = cache_dir() / "ysc" / f"requests_{script}.json"
    if not rp.is_file():
        raise SystemExit(f"{rp} missing: run python -m gta5.ysc_requests {script}")
    req = json.loads(rp.read_text(encoding="utf-8"))
    strings = load_strings()
    idx = AssetIndex.load_or_build()
    fidx = FileIndex()
    ac = ArchiveCache()

    def where(ext: str, name: str) -> str | None:
        loc = idx.locate(ext, name)
        return f"{loc[0]}/{loc[1]}" if loc else None

    out: dict = {"ped models": {}, "vehicle models": {}, "prop models": {}, "vehicle recordings": {},
                 "cutscenes": dict(static.get("cutscenes", {})), "clip dictionaries": dict(static.get("clip dictionaries", {})),
                 "cutscene models": {}}

    def add(name: str, kinds: set[str], source: str) -> None:
        low = name.lower()
        yft = where("yft", low)
        if low.startswith(("a_", "s_", "u_", "g_", "ig_", "cs_", "csb_", "player_", "hc_", "mp_")) or (
                "meta:peds" in kinds and "meta:vehicles" not in kinds):
            if yft:
                out["ped models"][low] = yft
        elif "meta:vehicles" in kinds or (yft and "/vehicles" in yft.lower()):
            out["vehicle models"][low] = yft
        else:
            loc = where("ydr", low) or where("yft", low) or where("ydd", low)
            if loc:
                out["prop models"][low] = loc
    for h in req["models"]:
        e = strings.get(int(h, 16))
        if e:
            add(e[0], set(e[1]), "request")
    for cut, loc in out["cutscenes"].items():
        if not loc:
            continue
        arch, entry = loc.rsplit("/", 1)
        cm = cut_models(bytes(ac.read((arch, entry))), strings)
        out["cutscene models"][cut] = cm
        for kind, names in cm.items():
            for n in names:
                e = strings.get(joaat(n)) or (n, [])
                add(n, set(e[1]) | ({"meta:vehicles"} if kind == "vehicle" else set()), cut)
    # the static ped list is short and mission-specific (no shared tables): keep all of it, since
    # some peds are requested through deeper helper chains than the data flow follows
    for m, loc in static.get("ped models", {}).items():
        if loc:
            out["ped models"].setdefault(m, loc)
    for r in req["recordings"]:
        out["vehicle recordings"][r] = fidx.locate("yvr", r)
    # the same for the static recording list: the request trace only follows literal (name, number) arguments, and
    # missions build most of theirs in loops and helpers (franklin0's chase, fchase014: the clean rebuild had 706
    # recordings against the scripted runs' 1170 and franklin0 stalled waiting for it); the static list holds every
    # recording name the script carries that the install has, and is mission-specific
    for r, loc in static.get("vehicle recordings", {}).items():
        if loc:
            out["vehicle recordings"].setdefault(r.lower(), loc)
    p = cache_dir() / "ysc" / f"assets_runtime_{script}.json"
    p.write_text(json.dumps(out, indent=1), encoding="utf-8")
    for k, v in out.items():
        missing = sum(1 for x in v.values() if x is None) if k != "cutscene models" else 0
        print(f"  {k}: {len(v)}" + (f" ({missing} not in the install)" if missing else ""))
    return out


def gap_assets(dumps: list[str]) -> dict:
    """What headless runs asked for and did not get (run_story.gd --dump: ScriptHost.gaps), in the
    asset-list shape: model hashes named and sorted into peds / vehicles / props, clip
    dictionaries and vehicle recordings located in the install. Requests the static analysis
    misses (names built at run time, deep helper chains) come in this way."""
    from gta5.assets import AssetIndex
    from gta5.ysc_assets import FileIndex
    from gta5.ysc_strings import load as load_strings

    strings = load_strings()
    idx = AssetIndex.load_or_build()
    fidx = FileIndex()
    out: dict = {"ped models": {}, "vehicle models": {}, "prop models": {}, "clip dictionaries": {}, "vehicle recordings": {}}

    def where(ext: str, name: str) -> str | None:
        loc = idx.locate(ext, name)
        return f"{loc[0]}/{loc[1]}" if loc else None
    for d in dumps:
        for k in json.loads(Path(d).read_text()).get("gaps", {}):
            kind, _, what = k.partition(": ")
            if kind == "model" and what.startswith("0x"):
                e = strings.get(int(what, 16))
                if not e:
                    continue
                low, kinds = e[0].lower(), set(e[1])
                yft = where("yft", low)
                if low.startswith(("a_", "s_", "u_", "g_", "ig_", "cs_", "csb_", "player_", "hc_", "mp_")) or "meta:peds" in kinds:
                    if yft:
                        out["ped models"][low] = yft
                elif "meta:vehicles" in kinds or (yft and "/vehicles" in yft.lower()):
                    out["vehicle models"][low] = yft
                else:
                    loc = where("ydr", low) or yft or where("ydd", low)
                    if loc:
                        out["prop models"][low] = loc
            elif kind == "clip dictionary":
                out["clip dictionaries"][what] = fidx.locate("ycd", what)
            elif kind == "vehicle recording":
                out["vehicle recordings"][what] = fidx.locate("yvr", what)
    return out


def export_peds(models: list[str], variations: dict, all_players: bool) -> dict:
    from gta5.pedexport import OUT, PLAYERS as PLAYER_PEDS, PedContext, export_ped

    ctx = PedContext.create()
    res = {}
    for m in models:
        t0 = time.time()
        extra = {int(c): set(ds) for c, ds in variations.get(m, {}).items()}
        # a re-export keeps the drawables an earlier export had (another mission's outfits)
        prev = OUT / m / "ped.json"
        if prev.is_file():
            for c, cd in json.loads(prev.read_text()).get("components", {}).items():
                for di, dd in enumerate(cd.get("drawables", [])):
                    if dd.get("exported"):
                        extra.setdefault(int(c), set()).add(di)
        try:
            s = export_ped(m, ctx, extra=extra, everything=True if all_players else None)
        except Exception as ex:  # noqa: BLE001
            print(f"  {m}: FAILED {type(ex).__name__}: {ex}")
            res[m] = {"error": f"{type(ex).__name__}: {ex}"}
            continue
        res[m] = s
        kind = "player" if m in PLAYER_PEDS else ("packed" if s["packed"] else "streamed")
        print(f"  {m} ({kind}): {s['exported']}/{s['drawables']} drawables ({s['placeholders']} empty, "
              f"{s['missing']} missing), {s['textures']} textures, {s['vertices']} vertices, "
              f"{s['bytes'] / 1e6:.1f} MB glb ({time.time() - t0:.1f} s)")
    idx_p = OUT / "index.json"
    old = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
    old.update({m: {k: v for k, v in s.items() if k != "model"} for m, s in res.items() if "error" not in s})
    idx_p.write_text(json.dumps(dict(sorted(old.items())), indent=1))
    return res


def tag_names() -> dict[int, str]:
    from gta5.pedexport import OUT

    out: dict[int, str] = {}
    files = sorted(OUT.glob("*/ped.json"), key=lambda p: (not p.parent.name.startswith("player_"), p.parent.name))
    for p in files:
        for b in json.loads(p.read_text())["bones"]:
            out.setdefault(int(b["tag"]), b["name"])
    return out


def export_clips(dicts: dict[str, str | None]) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.missionclips import OUT, export_dictionary, vehicle_bone_names, write_index
    from gta5.ycd import parse_ycd

    ac = ArchiveCache()
    tags = tag_names()
    if not tags:
        raise SystemExit("export the peds first (bone names come from their skeletons)")
    obj_names = vehicle_bone_names()  # object / vehicle clips keep their own bones' tracks (missions round 19)
    docs, res = {}, {}
    for name, loc in sorted(dicts.items()):
        if not loc:
            print(f"  {name}: not in the install")
            continue
        arch, entry = loc.rsplit("/", 1)
        try:
            cd = parse_ycd(ac.read((arch, entry)))
            doc = export_dictionary(name, cd, tags, OUT, (arch, entry), object_names=obj_names)
        except Exception as ex:  # noqa: BLE001
            print(f"  {name}: FAILED {type(ex).__name__}: {ex}")
            res[name] = {"error": str(ex)}
            continue
        docs[name] = doc
        cl = doc["clips"].values()
        res[name] = {"clips": len(doc["clips"]), "with_mover": sum(1 for c in cl if c["mover"]),
                     "dropped_tracks": sum(c["dropped_tracks"] for c in cl),
                     "object_tracks": sum(c.get("object_tracks", 0) for c in cl)}
        print(f"  {name}: {res[name]['clips']} clips ({res[name]['with_mover']} with mover, "
              f"{res[name]['dropped_tracks']} tracks of non-ped bones dropped, "
              f"{res[name]['object_tracks']} object / vehicle bone tracks kept)")
    write_index(OUT, docs)
    return res


def export_recordings(recs: dict[str, str | None]) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.rsc7 import ResourceError
    from gta5.yvr import check_recording, parse_yvr

    ac = ArchiveCache()
    out = REPO_ROOT / "gamedata" / "recordings"
    out.mkdir(parents=True, exist_ok=True)
    res = {}
    for name, loc in sorted(recs.items()):
        if not loc:
            print(f"  {name}: not in the install")
            continue
        arch, entry = loc.rsplit("/", 1)
        try:
            r = parse_yvr(ac.read((arch, entry)), name)
        except ResourceError as e:   # e.g. an empty yvr the game ships (12-15: the static recording lists reach a few)
            print(f"  {name}: skipped ({e})")
            continue
        chk = check_recording(r)
        (out / f"{name}.json").write_text(json.dumps({"name": name, "duration": r.duration, "source": [arch, entry],
                                                      "fields": ["t", "px", "py", "pz", "vx", "vy", "vz", "rx", "ry",
                                                                 "rz", "fx", "fy", "fz", "steer", "throttle", "brake",
                                                                 "handbrake"],
                                                      "rows": r.to_rows()}, separators=(",", ":")))
        res[name] = chk
        print(f"  {name}: {chk['entries']} samples, {chk['duration']:.2f} s, speed ratio "
              f"{chk.get('speed_ratio_median')}, forward/travel cos {chk.get('forward_travel_cos_median')}")
    idx = out / "index.json"
    old = json.loads(idx.read_text()) if idx.is_file() else {}
    old.update(res)
    idx.write_text(json.dumps(dict(sorted(old.items())), indent=1))
    return res


LOCOMOTION_DICTS = ("move_m@generic", "move_f@generic")


def mission_scripts(script: str) -> list[str]:
    """``story``: every script of the flow's mission table (build/flow_table.json, flow_dump.gd);
    otherwise the script itself."""
    if script != "story":
        return [script]
    from gta5.ysc_flow import table

    doc = json.loads((REPO_ROOT / "build" / "flow_table.json").read_text())
    names = sorted(p.stem for p in (REPO_ROOT / "gamedata" / "scripts").glob("*.qsc"))
    return sorted({m["script"].lower() for m in table(doc, names) if not m["script"].startswith("0x")})


def export_waypoints(scripts: list[str]) -> dict:
    """The waypoint recordings the scripts name -> gamedata/waypoints/<name>.json (+ index.json:
    route -> check_route summary and the scripts that use it)."""
    from gta5.assets import ArchiveCache
    from gta5.ysc_install import story_scripts
    from gta5.ywr import RouteIndex, check_route, parse_ywr, script_routes

    ri = RouteIndex()
    names = ri.names()
    installed = story_scripts()
    users: dict[str, list[str]] = {}
    for sc in scripts:
        if sc not in installed:
            print(f"  {sc}: not an installed script")
            continue
        for r in script_routes(installed[sc].load(), names):
            users.setdefault(r, []).append(sc)
    ac = ArchiveCache()
    out = REPO_ROOT / "gamedata" / "waypoints"
    out.mkdir(parents=True, exist_ok=True)
    res = {}
    for name in sorted(users):
        arch, entry = ri.locate(name).rsplit("/", 1)
        r = parse_ywr(ac.read((arch, entry)), name)
        chk = check_route(r) | {"scripts": users[name]}
        (out / f"{name}.json").write_text(json.dumps({
            "name": name, "vehicle": r.vehicle, "length": r.length, "source": [arch, entry],
            "fields": ["x", "y", "z", "heading", "speed", "flags", "extra0", "extra1"], "rows": r.to_rows()},
            separators=(",", ":")))
        res[name] = chk
    # route followers stride with the generic locomotion clips (ScriptPed.locomote)
    from gta5.ysc_assets import FileIndex

    loco = REPO_ROOT / "gamedata" / "anims"
    missing = {n: FileIndex().locate("ycd", n) for n in LOCOMOTION_DICTS if not (loco / n).is_dir()}
    if missing:
        export_clips(missing)
    per = {s: sum(1 for u in users.values() if s in u) for s in scripts}
    print(f"  {len(res)} routes from {len(scripts)} scripts: " + ", ".join(f"{k} {v}" for k, v in per.items() if v))
    idx = out / "index.json"
    old = json.loads(idx.read_text()) if idx.is_file() else {}
    old.update(res)
    idx.write_text(json.dumps(dict(sorted(old.items())), indent=1))
    return res


def prop_lights(d) -> list[dict]:
    """The drawable's own lights (CLightAttr, drawable.parse_light_attr) in the prop's frame,
    Godot axes: what a prop carries when a script creates it (prologue1's light rig
    prop_1st_prologue_scene: 5 spot lights)."""
    out = []
    for l in getattr(d, "lights", None) or []:
        p, v = l.position, l.direction
        out.append({"type": {1: "point", 2: "spot", 4: "capsule"}.get(l.light_type, str(l.light_type)),
                    "pos": [round(p[0], 4), round(p[2], 4), round(-p[1], 4)],
                    "dir": [round(v[0], 4), round(v[2], 4), round(-v[1], 4)],
                    "colour": [round(c / 255.0, 4) for c in l.colour], "intensity": l.intensity,
                    "falloff": l.falloff, "falloff_exponent": l.falloff_exponent,
                    "cone_inner": l.cone_inner, "cone_outer": l.cone_outer, "flags": l.flags,
                    "time_flags": l.time_flags, "bone": l.bone_id})
    return out


PROPS_DIR = REPO_ROOT / "gamedata" / "props"


class IndexLock:
    """An exclusive lock beside a shared index (``<index>.lock``, made with O_EXCL).

    The worktrees share one ``gamedata/`` through junctions, so two exporters can update the same
    index at once. A lock older than ``stale_s`` is taken over (an exporter that died holding it)."""

    def __init__(self, path: Path, timeout_s: float = 120.0, stale_s: float = 600.0) -> None:
        self.lock = path.with_name(path.name + ".lock")
        self.timeout_s = timeout_s
        self.stale_s = stale_s

    def __enter__(self) -> "IndexLock":
        import os

        t0 = time.time()
        while True:
            try:
                fd = os.open(self.lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                os.write(fd, str(os.getpid()).encode())
                os.close(fd)
                return self
            except FileExistsError:
                try:
                    if time.time() - self.lock.stat().st_mtime > self.stale_s:
                        self.lock.unlink(missing_ok=True)
                        continue
                except FileNotFoundError:
                    continue
                if time.time() - t0 > self.timeout_s:
                    raise TimeoutError(f"{self.lock} held for over {self.timeout_s:.0f} s")
                time.sleep(0.05)

    def __exit__(self, *_exc) -> None:
        self.lock.unlink(missing_ok=True)


def merge_index(idx_p: Path, entries: dict[str, dict]) -> dict:
    """Adds ``entries`` to the JSON index at ``idx_p`` under its lock: the index is re-read at write
    time and replaced atomically (temp file + os.replace), so entries another exporter wrote while
    this one ran are kept. (Before missions round 22 export_props read the index when it started and
    wrote that copy back when it ended: two exporters running at once over the shared gamedata lost
    each other's entries, 153 of the 528 prop .glb files had none and HAS_MODEL_LOADED never
    answered for them.) Returns the merged index."""
    import os

    idx_p.parent.mkdir(parents=True, exist_ok=True)
    with IndexLock(idx_p):
        index = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
        index.update(entries)
        index = dict(sorted(index.items()))
        tmp = idx_p.with_name(f"{idx_p.name}.{os.getpid()}.tmp")
        tmp.write_text(json.dumps(index, indent=1))
        os.replace(tmp, idx_p)
    return index


def prop_entry(name: str, rep, arch: dict, notes, lights: list) -> dict:
    """props/index.json's entry of one prop (what ScriptHost reads: bounds, LOD distance, lights)."""
    return {"glb": f"{name}.glb", "triangles": rep.triangles, "missing_textures": rep.textures_missing,
            "bb_min": arch.get("bb_min"), "bb_max": arch.get("bb_max"), "lod_dist": arch.get("lod_dist"),
            "source": notes, "lights": lights}


def _prop_converter():
    """name -> (glb bytes, index entry) through the archetype's drawable (game data)."""
    from export_gltf import Resolver  # type: ignore

    from gta5.export import drawable_to_gltf

    res = Resolver()

    def convert(name: str) -> tuple[bytes, dict]:
        d, arch, notes = res.drawable(name)
        g, rep = drawable_to_gltf(d, res.texture_lookup(d, arch, notes), lod="high", name=name)
        return g.to_glb(), prop_entry(name, rep, arch, notes, prop_lights(d))
    return convert


def export_props(models: list[str], out: Path | None = None, convert=None) -> dict:
    """Prop models (CREATE_OBJECT, sync-scene anchors such as prop_1st_prologue_scene):
    the archetype's drawable (YDR / YDD / YFT by the asset index, export_gltf's
    resolver) with its texture-dictionary chain -> gamedata/props/<model>.glb,
    plus props/index.json (bounds, LOD distance, triangles), merged under its lock."""
    import sys as _sys

    out = out or PROPS_DIR
    out.mkdir(parents=True, exist_ok=True)
    convert = convert or _prop_converter()
    done: dict = {}
    entries: dict[str, dict] = {}
    for name in sorted(models):
        try:
            glb, entry = convert(name)
        except Exception as ex:  # noqa: BLE001
            print(f"  {name}: FAILED {type(ex).__name__}: {ex}", file=_sys.stderr)
            done[name] = {"error": f"{type(ex).__name__}: {ex}"}
            continue
        (out / f"{name}.glb").write_bytes(glb)
        entries[name] = entry
        done[name] = {"triangles": entry["triangles"], "missing_textures": len(entry["missing_textures"] or [])}
        if len(entries) >= 25:  # a long batch publishes as it goes
            merge_index(out / "index.json", entries)
            entries = {}
    merge_index(out / "index.json", entries)
    ok = [n for n, v in done.items() if "error" not in v]
    print(f"  {len(ok)}/{len(models)} props exported")
    return done


def unindexed_props(out: Path | None = None) -> list[str]:
    """Prop .glb files in ``out`` with no props/index.json entry."""
    out = out or PROPS_DIR
    idx_p = out / "index.json"
    index = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
    return sorted(p.stem for p in out.glob("*.glb") if p.stem not in index)


def reindex_props(out: Path | None = None, convert=None) -> dict:
    """Index entries for every prop .glb the index lacks (the lost updates above): each is converted
    again from the player's files and its entry merged; the .glb is rewritten from the same source."""
    out = out or PROPS_DIR
    missing = unindexed_props(out)
    print(f"  {len(missing)} prop .glb files without an index entry")
    return export_props(missing, out, convert) if missing else {}


def export_facial(dicts: dict[str, str | None], run_dump: str) -> dict:
    """Facial clips (``X_facial``) baked through the expressions of each ped model that plays ``X``
    in a headless run (``run_story.gd --dump``: its scene_log pairs models and clips)."""
    from gta5.assets import ArchiveCache
    from gta5.missionclips import OUT
    from gta5.missionfacial import bake_for, merge_index
    from gta5.pedexport import PedContext
    from gta5.ycd import parse_ycd

    log = json.loads(Path(run_dump).read_text())["scene_log"]
    plays: dict[tuple[str, str], set[str]] = {}
    for _f, _sid, model, d, clip, *_rest in log:
        if model and not model.startswith("handle "):
            plays.setdefault((d, clip), set()).add(model)
    ctx = PedContext.create()
    ac = ArchiveCache()
    res: dict = {}
    for d in sorted({d for d, _c in plays}):
        loc = dicts.get(d)
        if not loc:
            continue
        arch, entry = loc.rsplit("/", 1)
        cd = parse_ycd(ac.read((arch, entry)))
        for (dd, clip), models in sorted(plays.items()):
            if dd != d or cd.clip(clip + "_facial") is None:
                continue
            baked = bake_for(d, cd, clip + "_facial", sorted(models), ctx)
            merge_index(OUT, d, clip + "_facial", baked)
            res[f"{d}/{clip}_facial"] = baked
            for m, b in baked.items():
                print(f"  {d}/{clip}_facial @ {m}: " + ("no expressions (NULL dictionary)" if b.get("no_expressions") else
                      f"{b['bones']} bones, {b['tracks']} tracks, {b['inputs']} controls fed, {b['frames']} frames, "
                      f"expressions {len(b['expressions'])}, stacks ok {b['stacks_ok']}"))
    return res


def export_vehicles(models: list[str]) -> None:
    from gta5.vehexport import export_models

    root = REPO_ROOT / "gamedata" / "vehicles"
    idx = root / "index.json"
    old = json.loads(idx.read_text()) if idx.is_file() else {}
    for m in models:  # one at a time: a model missing from the story database is skipped, not fatal
        try:
            export_models([m])
        except KeyError as ex:
            print(f"  {m}: not in the story-mode vehicle database ({ex}); skipped")
            continue
        new = json.loads(idx.read_text()) if idx.is_file() else {}
        old.update(new)  # export_models writes only its batch
    idx.write_text(json.dumps(dict(sorted(old.items())), indent=1))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("script")
    ap.add_argument("--only", default="peds,clips,recordings,props,vehicles")
    ap.add_argument("--peds", default="", help="comma list overriding the asset list's ped models")
    ap.add_argument("--variations", default="")
    ap.add_argument("--players", default="", help="player peds the mission plays as (prologue1: player_zero,player_two; "
                    "armenian1: player_one); the script hashes them, so the asset list may not name them")
    ap.add_argument("--all-player-components", action="store_true")
    ap.add_argument("--runtime", action="store_true",
                    help="export what the script can request (ysc_requests + its cutscenes' models), not ysc_assets' full list")
    ap.add_argument("--from-dump", default="", help="comma list of run_story --dump files: export their asset gaps")
    ap.add_argument("--run-dump", default="", help="run_story.gd --dump output (facial: which models play which clips)")
    a = ap.parse_args()
    t0 = time.time()
    only = set(a.only.split(","))
    if a.script.lower() == "reindex-props":  # props/index.json entries for every .glb that has none
        rep = reindex_props()
        print(f"  reindexed {sum(1 for v in rep.values() if 'error' not in v)}, failed "
              f"{sorted(n for n, v in rep.items() if 'error' in v)}; still unindexed {len(unindexed_props())}")
        return
    if only == {"waypoints"}:  # needs no asset list
        export_waypoints(mission_scripts(a.script.lower()))
        print(f"done in {time.time() - t0:.0f} s")
        return
    assets = runtime_assets(a.script.lower()) if a.runtime else _assets(a.script.lower())
    if a.from_dump:
        # only what the runs found missing (iterate: export, run again, export the next gaps)
        assets = gap_assets(a.from_dump.split(","))
        for k, v in assets.items():
            if v:
                print(f"  from runs: {k}: {sorted(v)}")
    summary: dict = {}
    if "peds" in only:
        models = [m for m in (a.peds.split(",") if a.peds else assets.get("ped models", {})) if m and m != "weapon_unarmed"]
        players = [p for p in a.players.split(",") if p]
        models = players + [m for m in models if m not in players]
        variations = json.loads(Path(a.variations).read_text()) if a.variations else {}
        print(f"peds ({len(models)})")
        summary["peds"] = export_peds(models, variations, a.all_player_components)
    if "clips" in only:
        print(f"clip dictionaries ({len(assets.get('clip dictionaries', {}))})")
        summary["clips"] = export_clips(assets.get("clip dictionaries", {}))
    if "recordings" in only:
        print(f"vehicle recordings ({len(assets.get('vehicle recordings', {}))})")
        summary["recordings"] = export_recordings(assets.get("vehicle recordings", {}))
    if "waypoints" in only:
        print("waypoint recordings")
        summary["waypoints"] = export_waypoints(mission_scripts(a.script.lower()))
    if "facial" in only:
        if not a.run_dump:
            raise SystemExit("--only facial needs --run-dump (run_story.gd --dump=<json>)")
        print("facial clips")
        summary["facial"] = export_facial(assets.get("clip dictionaries", {}), a.run_dump)
    if "props" in only:
        print(f"prop models ({len(assets.get('prop models', {}))})")
        summary["props"] = export_props(sorted(assets.get("prop models", {})))
    if "vehicles" in only:
        print(f"vehicle models ({len(assets.get('vehicle models', {}))})")
        export_vehicles(sorted(assets.get("vehicle models", {})))
    rep = cache_dir() / "ysc" / f"export_{a.script.lower()}.json"
    old = json.loads(rep.read_text()) if rep.is_file() else {}
    old.update(summary)
    rep.write_text(json.dumps(old, indent=1, default=str))
    print(f"done in {time.time() - t0:.0f} s; summary -> {rep}")


if __name__ == "__main__":
    main()
