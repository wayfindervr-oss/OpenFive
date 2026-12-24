"""Export the particle assets for the runtime (``scripts/fx/``): ``gamedata/ptfx/``.

    cd converter
    ..\\_tools\\py\\Scripts\\python.exe -m gta5.ptfx_export [--lists core cut_armenian1 ...] [--no-ambient]

Writes (derived from the player's files, gitignored):

* ``gamedata/ptfx/<fxlist>/fx.json``: every effect / emitter / particle rule of the dictionary
  (``ptfx.fxlist_json``: keyframes as ``[t, 1/dt, 0, 0, x, y, z, w]`` rows);
* ``gamedata/ptfx/tex/<texture>.png``: every texture of the exported dictionaries (RGBA, full size,
  the game's own pixels; the runtime builds mipmaps);
* ``gamedata/ptfx/index.json``: the dictionaries and their effect names, where each texture lives,
  the texture-sheet grids (``common/data/effects/ptxclipregions.dat``: columns, rows and the per-frame
  clip rectangles), and the ambient entity-effect table (``entityfx.dat`` ENTITYFX_AMBIENT_PTFX);
* ``gamedata/ptfx/ambient.json``: every placed ambient entity effect of the story-mode map (archetype
  ``CExtensionDefParticleEffect`` 2dfx whose tag is in the ambient table, on entities of the active ymaps
  of ``gta5_active_ymaps.json``), in GTA world space.

Default lists: every story winner (``ptfx_survey.winners``, Online packs left out).
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

import numpy as np  # noqa: E402

from .paths import REPO_ROOT, cache_dir  # noqa: E402

DATA_EFFECTS = ("update/update.rpf", "common.rpf")  # update copy first


def out_root() -> Path:
    return Path(os.environ.get("QUESTCITY_GAMEDATA", str(REPO_ROOT / "gamedata"))) / "ptfx"


def _read_text(ac, name: str) -> str:
    for arch in DATA_EFFECTS:
        sub = "common/data/effects/" if arch.startswith("update") else "data/effects/"
        try:
            return bytes(ac.read((arch, sub + name))).decode("latin-1")
        except FileNotFoundError:
            continue
    raise FileNotFoundError(name)


# --- data files ------------------------------------------------------------------------------------

def parse_clip_regions(text: str) -> dict[str, list]:
    """``ptxclipregions.dat``: a version line, a count, then per texture ``name cols rows`` followed by
    cols x rows clip rectangles (u min, u max, v min, v max) in frame order (row-major)."""
    toks = text.split()
    out: dict[str, list] = {}
    i = 0
    # header: version, count
    while i < len(toks) and not (toks[i][0].isalpha() or toks[i][0] == "_"):
        i += 1
    while i + 2 < len(toks):
        name = toks[i]
        cols, rows = int(toks[i + 1]), int(toks[i + 2])
        n = cols * rows * 4
        vals = [float(x) for x in toks[i + 3: i + 3 + n]]
        if len(vals) != n:
            raise ValueError(f"ptxclipregions: {name} truncated")
        out[name.lower()] = [cols, rows, [round(v, 6) for v in vals]]
        i += 3 + n
    return out


AMBIENT_COLUMNS = ("asset", "fx", "ignoreRot", "always", "sunThresh", "rainThresh", "windThresh", "tempMin",
                   "tempMax", "timeMin", "timeMax", "rainEvo", "windEvo", "maxWindEvo", "tempEvoMin", "tempEvoMax",
                   "nightProbMult", "isTrig", "trigTimeMin", "trigTimeMax")


def parse_entityfx(text: str) -> dict[str, dict]:
    """The ENTITYFX_AMBIENT_PTFX table of ``entityfx.dat``: tag -> asset, effect and creation thresholds."""
    out: dict[str, dict] = {}
    on = False
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("ENTITYFX_AMBIENT_PTFX_START"):
            on = True
            continue
        if s.startswith("ENTITYFX_AMBIENT_PTFX_END"):
            break
        if not on or not s or s.startswith("#"):
            continue
        t = s.split()
        if len(t) < 3:
            continue
        row: dict = {"asset": t[1], "fx": t[2]}
        for k, v in zip(AMBIENT_COLUMNS[2:], t[3:]):
            row[k] = float(v)
        out[t[0].upper()] = row
    return out


# --- dictionaries ----------------------------------------------------------------------------------

def _export_list(job: tuple[str, list, str]) -> dict:
    from .assets import ArchiveCache
    from .ptfx import fxlist_json, parse_ypt

    name, loc, out = job
    ac = ArchiveCache()
    try:
        fx = parse_ypt(ac.read((loc[0], loc[1])), with_textures=True, with_drawables=False)
    finally:
        ac.close()
    d = Path(out) / name
    d.mkdir(parents=True, exist_ok=True)
    doc = fxlist_json(fx)
    # one bundle per effect (the effect, its emitter / particle rules and every effect its particles spawn,
    # recursively): the runtime parses only what it plays (core alone is 13.8 MB of JSON)
    for en in doc["effects"]:
        bundle = {"list": name, "effects": {}, "emitters": {}, "particles": {}}
        todo = [en]
        while todo:
            e = todo.pop()
            if e in bundle["effects"] or e not in doc["effects"]:
                continue
            ed = doc["effects"][e]
            bundle["effects"][e] = ed
            for ev in ed["events"]:
                if ev["emitter"] in doc["emitters"]:
                    bundle["emitters"][ev["emitter"]] = doc["emitters"][ev["emitter"]]
                pr = doc["particles"].get(ev["particle"])
                if pr is not None:
                    bundle["particles"][ev["particle"]] = pr
                    for k in ("spawnAtRatio", "spawnOnCollision"):
                        if pr.get(k):
                            todo.append(pr[k]["effect"])
        (d / f"{en.lower()}.json").write_text(json.dumps(bundle, separators=(",", ":")))
    tex_dir = Path(out) / "tex"
    tex_dir.mkdir(parents=True, exist_ok=True)
    texs = []
    from PIL import Image

    for t in (fx.textures.textures if fx.textures else []):
        p = tex_dir / f"{t.name.lower()}.png"
        texs.append(t.name.lower())
        if not p.is_file():
            Image.fromarray(t.decode(0), "RGBA").save(p, optimize=False, compress_level=6)
        write_texture_import(p)
    return {"name": name, "effects": sorted(fx.effect_rules), "textures": texs, "drawables": doc["drawables"]}


PTFX_IMPORT = (
    '[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\n\n[params]\n\n'
    "compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\n"
    "compress/hdr_compression=1\ncompress/normal_map=2\ncompress/channel_pack=0\n"
    "mipmaps/generate=true\nmipmaps/limit=-1\nprocess/fix_alpha_border=true\n"
    "detect_3d/compress_to=0\n"
)


def write_texture_import(png: Path) -> bool:
    """Godot import settings for a particle texture (stability round 12): VRAM compressed (S3TC on the desktop,
    ETC2 / ASTC on the Quest: the game's own sheets are DXT), mipmaps made at import. Left alone the editor imports
    them lossless without mipmaps, and the runtime (scripts/fx/ptfx_library.gd) decoded the raw PNGs and built
    their mipmaps on the CPU instead: hundreds of ms a 2048 px sheet on the headset. The pack is then made without
    --raw (converter/godot/pack_dir.gd: the ETC2 variants in, the PNG sources out). True when written."""
    imp = png.with_name(png.name + ".import")
    if imp.is_file():
        old = imp.read_text()
        if "compress/mode=2\n" in old and "mipmaps/generate=true\n" in old:
            return False  # Godot keeps its own remap / deps sections; same parameters: leave it
    imp.write_text(PTFX_IMPORT)
    return True


# --- ambient placements ----------------------------------------------------------------------------

def _scan_ytyps(locs: list) -> dict[int, list]:
    from .assets import ArchiveCache
    from .hashes import meta_hash
    from .meta import ArrayRef, Meta, Pso, is_pso

    pfx = meta_hash("CExtensionDefParticleEffect")
    ac = ArchiveCache()
    out: dict[int, list] = {}
    for loc in locs:
        try:
            res = ac.read(tuple(loc))
            if hasattr(res, "system"):
                m = Meta(res.system, res.graphics)
            else:
                b = bytes(res)
                if not is_pso(b):
                    continue
                m = Pso(b)
            r = m.root()
            for ap in m.array(r["archetypes"]):
                ex = ap.get("extensions")
                if not isinstance(ex, ArrayRef) or not isinstance(ap["name"], int):
                    continue
                rows = []
                for e in m.array(ex):
                    if e.type_hash != pfx:
                        continue
                    v = e.values
                    # field names hash with case (meta_hash): offsetPosition, offsetRotation, fxName, fxType,
                    # boneTag, scale, probability, flags, color
                    g = {k: v.get(f"0x{meta_hash(k):08X}", v.get(k)) for k in
                         ("offsetPosition", "offsetRotation", "fxName", "fxType", "boneTag", "scale", "probability",
                          "flags", "color")}
                    rows.append([str(g["fxName"]), list(g["offsetPosition"]), list(g["offsetRotation"]),
                                 float(g["scale"]), int(g["probability"]), int(g["flags"]), int(g["color"]),
                                 int(g["fxType"]), int(g["boneTag"])])
                if rows:
                    out.setdefault(int(ap["name"]), [])
                    for rr in rows:
                        if rr not in out[int(ap["name"])]:
                            out[int(ap["name"])].append(rr)
        except Exception:  # noqa: BLE001
            continue
    ac.close()
    return out


def _qmul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz)


def _qrot(q, v):
    x, y, z, w = q
    u = np.array([x, y, z])
    v = np.asarray(v, float)
    return v + 2 * np.cross(u, np.cross(u, v) + w * v)


def ambient_placements(table: dict[str, dict], jobs: int) -> list:
    from . import mapindex
    from .assets import AssetIndex

    idx = AssetIndex.load_or_build()
    locs = [l for ls in idx.files.get("ytyp", {}).values() for l in ls]
    chunks = [locs[i::jobs * 2] for i in range(jobs * 2)]
    ext: dict[int, list] = {}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_scan_ytyps, chunks):
            for k, v in part.items():
                cur = ext.setdefault(k, [])
                for r in v:
                    if r not in cur:
                        cur.append(r)
    ymaps, ents, _ = mapindex.load()
    act = set(int(x) for x in json.loads((cache_dir() / "gta5_active_ymaps.json").read_text())["active"])
    want = {h for h, rows in ext.items() if any(r[0].upper() in table for r in rows)}
    sel = np.where(np.isin(ents["archetype"], np.array(sorted(want), dtype=np.uint32)))[0]
    out = []
    seen = set()
    for i in sel:
        e = ents[i]
        if int(e["ymap"]) not in act:
            continue
        q = [float(x) for x in e["rot"]]
        wq = (-q[0], -q[1], -q[2], q[3])  # ymap rotations are stored inverted
        for tag, off, rot, scale, prob, flags, color, fxtype, bone in ext[int(e["archetype"])]:
            if tag.upper() not in table:
                continue
            p = np.asarray(e["pos"], float) + _qrot(wq, np.asarray(off, float) * [e["scale_xy"], e["scale_xy"], e["scale_z"]])
            r = _qmul(wq, tuple(rot))
            key = (tag.upper(), round(p[0], 2), round(p[1], 2), round(p[2], 2))
            if key in seen:
                continue
            seen.add(key)
            out.append([tag.upper(), round(float(p[0]), 3), round(float(p[1]), 3), round(float(p[2]), 3),
                        [round(float(x), 5) for x in r], round(scale, 4), prob, flags, color, int(e["archetype"]), str(ymaps[int(e["ymap"])]["name"])])
    out.sort(key=lambda r: (round(r[1] / 512), round(r[2] / 512)))
    return out


def _scan_groups(path: str, root: str) -> dict:
    from .keys import load_keys
    from .meta import ArrayRef, Meta, Pso, is_pso
    from .rpf import BinaryEntry, RpfArchive

    from .hashes import meta_hash

    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict = {}

    def f(v, name: str):  # a field by name, or by its hash label when the schema has no name for it
        x = v.get(name)
        return x if x is not None else v.get(f"0x{meta_hash(name):08X}")

    def visit(a) -> None:
        for e in a.files():
            p = f"{a.path}/{a.entry_path(e)}".lower()
            if isinstance(e, BinaryEntry) and e.ext == "rpf":
                if "dlcpacks/mp" in p or "dlc_patch/mp" in p:
                    continue
                try:
                    visit(a.open_nested(e))
                except Exception:  # noqa: BLE001
                    pass
                continue
            if e.ext != "ymf":
                continue
            try:
                d = a.read(e)
                m = Pso(bytes(d)) if not hasattr(d, "system") and is_pso(bytes(d)) else Meta(d.system, d.graphics)
                r = m.root()
            except Exception:  # noqa: BLE001
                continue
            groups = f(r, "MapDataGroups")
            if not isinstance(groups, ArrayRef):
                continue
            for g in m.array(groups):
                hours = int(f(g, "HoursOnOff") or 0)
                wt = f(g, "WeatherTypes")
                weathers = [int(x) for x in m.array(wt)] if isinstance(wt, ArrayRef) else []
                if hours == 0 and not weathers:
                    continue
                nm = f(g, "Name")
                out[f"{nm:08x}" if isinstance(nm, int) else str(nm).lower()] = [hours, weathers, int(f(g, "Flags") or 0), p]

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception:  # noqa: BLE001
        pass
    return out


def map_data_groups(jobs: int) -> dict:
    """The manifests' (``_manifest.ymf``) ``CMapDataGroup``s with a time or weather condition: ymap name
    (joaat hex) -> [HoursOnOff bit mask (bit h = on during hour h), WeatherTypes (joaat), Flags, source].
    E.g. vb_36_evening: hours 18-23, EXTRASUNNY / CLEAR / CLOUDS / SMOG. The engine streams such a ymap
    only while its hour bit is set and the weather is one of its types (fitted on fx_beach_campfires_1100:
    11:00, no beach-fire smoke). Story archives only (Online packs left out)."""
    from .paths import gta5_dir
    from .rpf import find_install_rpfs

    root = gta5_dir()
    rpfs = sorted((str(x) for x in find_install_rpfs(root)), key=lambda x: -os.path.getsize(x))
    out: dict = {}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_scan_groups, rpfs, [str(root)] * len(rpfs)):
            for k, v in part.items():
                # update / patch copies first (sorted by size: the base archives come first; let the
                # update's override)
                if k not in out or v[3].startswith("update/"):
                    out[k] = v
    return out


AMBIENT_TILE = 256.0  # metres; the runtime loads the tiles around the camera


def write_ambient(out: Path, amb: list, groups: dict | None = None) -> None:
    """``ambient/<tx>_<ty>.json`` per 256 m tile (GTA x, y floor-divided) + ``ambient/index.json`` (tile ->
    count): the runtime parses only the tiles around the camera (108k placements island-wide)."""
    import math
    import shutil
    from collections import defaultdict

    d = out / "ambient"
    if d.is_dir():
        shutil.rmtree(d)
    d.mkdir(parents=True)
    tiles: dict[str, list] = defaultdict(list)
    for r in amb:
        tiles[f"{math.floor(r[1] / AMBIENT_TILE)}_{math.floor(r[2] / AMBIENT_TILE)}"].append(r)
    for k, rows in tiles.items():
        (d / f"{k}.json").write_text(json.dumps(rows, separators=(",", ":")))
    (d / "index.json").write_text(json.dumps({"version": 1, "space": "gta", "tile": AMBIENT_TILE,
                                              "columns": ["tag", "x", "y", "z", "quat_xyzw", "scale", "probability",
                                                          "flags", "color", "archetype", "ymap"],
                                              "tiles": {k: len(v) for k, v in tiles.items()},
                                              # ymap name -> [HoursOnOff mask, WeatherTypes (joaat)]: conditional map data
                                              "groups": groups or {}}))


# --- main ------------------------------------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    from .assets import ArchiveCache
    from .ptfx_survey import copy_rank, is_online, load_listing, winners

    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--lists", nargs="*", help="fxlist names (default: every story winner)")
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 4) - 1))
    ap.add_argument("--no-ambient", action="store_true")
    ap.add_argument("--ambient-only", action="store_true", help="only the ambient placements (dictionaries kept)")
    ap.add_argument("--imports-only", action="store_true",
                    help="only (re)write the textures' import settings (write_texture_import); then Godot --import")
    args = ap.parse_args(argv)
    t0 = time.time()
    out = out_root()
    if args.imports_only:
        n = sum(write_texture_import(p) for p in sorted((out / "tex").glob("*.png")))
        print(f"{n} texture imports written ({out / 'tex'})")
        return 0
    out.mkdir(parents=True, exist_ok=True)
    listing = load_listing(args.jobs)
    win = winners(listing)
    names = [n.lower() for n in args.lists] if args.lists else sorted(n for n, l in win.items() if not is_online(l[0]))
    jobs = [] if args.ambient_only else [(n, win[n], str(out)) for n in names if n in win]
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        res = list(ex.map(_export_list, jobs))
    ac = ArchiveCache()
    grids = parse_clip_regions(_read_text(ac, "ptxclipregions.dat"))
    table = parse_entityfx(_read_text(ac, "entityfx.dat"))
    ac.close()
    ip = out / "index.json"
    index = json.loads(ip.read_text()) if ip.is_file() else {"lists": {}}
    tex_home = index.get("textures", {})
    for r in res:
        index["lists"][r["name"]] = {"effects": r["effects"], "textures": r["textures"], "drawables": r["drawables"],
                                     "source": "/".join(win[r["name"]][:2]), "rank": copy_rank(win[r["name"]][0])}
        for t in r["textures"]:
            tex_home.setdefault(t, r["name"])
    index["textures"] = tex_home
    index["grids"] = grids
    index["entityfx"] = table
    ip.write_text(json.dumps(index, separators=(",", ":")))
    print(f"{len(res)} dictionaries, {sum(len(r['effects']) for r in res)} effects, {len(tex_home)} textures, "
          f"{len(grids)} sheet grids, {len(table)} ambient tags ({time.time() - t0:.0f} s)")
    if not args.no_ambient:
        amb = ambient_placements(table, args.jobs)
        from .hashes import joaat as _j

        mdg = map_data_groups(args.jobs)
        names = {r[10] for r in amb}
        wnames = {_j(w): w for w in ("EXTRASUNNY", "CLEAR", "CLOUDS", "SMOG", "FOGGY", "OVERCAST", "RAIN", "THUNDER",
                                     "CLEARING", "NEUTRAL", "SNOW", "BLIZZARD", "SNOWLIGHT", "XMAS", "HALLOWEEN",
                                     "RAIN_HALLOWEEN", "SNOW_HALLOWEEN")}
        groups = {}
        for n in names:
            g = mdg.get(f"{_j(n):08x}") or mdg.get(n.lower())
            if g:
                groups[n] = [g[0], [wnames.get(w, f"0x{w:08X}") for w in g[1]]]
        write_ambient(out, amb, groups)
        print(f"map data groups: {len(mdg)} conditional, {len(groups)} hold ambient effects: "
              + ", ".join(f"{n} {v[0]:06x}" for n, v in sorted(groups.items())))
        from collections import Counter

        c = Counter(r[0] for r in amb)
        print(f"ambient: {len(amb)} placements, {len(c)} tags; top {c.most_common(8)} ({time.time() - t0:.0f} s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
