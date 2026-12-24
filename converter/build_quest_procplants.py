"""Procedural plants layer for the Quest world: the collision triangles the
game scatters its procedural plants on (tall grass blades, weeds and tufts
on lawns and verges; `procedural.meta` plant infos by procedural tag), per
256 m tile, with the plant infos, the `plantsmgr` models and textures, for
scripts/world/quest_procplants.gd. The Quest pack draws none of them: Forum
Drive's front lawn, Vespucci's lawn and Grove Street's verges read flat.

    _tools\\py\\Scripts\\python.exe converter\\build_quest_procplants.py [--out DIR] [--jobs N] [--near X Y R]

Sources (FORMATS.md "Procedural plants"): every `ma@<name>` bound (the
procedural material carriers) and the tagged polygons of the main map bounds
without a `ma@` copy; of a DLC-prefixed copy of a bound (`hei_sc1_11_0` next
to `sc1_11_0`) only the base is kept (both would double the density). Only
triangles whose procedural tag names plants or procedural objects (litter,
leaves, stones: `procObjInfos`, step 1 round 9) are written; the scatter itself
(gta5.procplants.scatter: density, scale, colour) runs at runtime around the
camera, deterministically: 12.5 M plants on 15.3 km2 would not fit a pack.

Output (DIR, default gamedata/quest_procplants, gitignored):
    index.json   tile size, tiles, the plant infos (all, in procedural.meta
                 order), plant indices per procedural tag, counts
    t/<tx>_<ty>.bin  "QPP1", u32 n, then n x 9 f32 corners (GTA axes),
                 n x u8 tag, n x u8 has-colour, n x 12 u8 corner RGBA
    models.bin   "QPM1", u32 models, per model: u32 id, f32 alpha test,
                 u32 vertices, u32 indices, positions (3 f32, GTA axes),
                 normals (3 f32), uv (2 f32), indices (u16; padded to 4 bytes)
    tex/txgrass<nn>.png  the plantsmgr textures used (RGBA)
    objs/<model>.glb, .json  the procedural object models used (the map
                 export's glb with GTA material extras), objs/tex/<key>.dds
                 their textures; index.json "objects" (procObjInfos rows in
                 procedural.meta order) and per tag its object indices
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

TILE = 256.0
MAGIC = b"QPP1"
SKIP_PREFIXES = ("h4_",)            # Cayo Perico (online only)
PROC_META = [("update/update.rpf", "common/data/materials/procedural.meta"), ("common.rpf", "data/materials/procedural.meta")]
PLANTS_YDD = [("update/update.rpf", "x64/models/plantsmgr.ydd"), ("x64a.rpf", "models/plantsmgr.ydd")]
PLANTS_YTD = ("x64a.rpf", "textures/plantsmgr.ytd")


@dataclass
class TileData:
    tris: list = field(default_factory=list)
    proc: list = field(default_factory=list)
    has: list = field(default_factory=list)
    ground: list = field(default_factory=list)


def dedupe_names(names: set[str], marker: str = "") -> set[str]:
    """Drop DLC-prefixed copies: `<m><pfx>_<base>` when `<m><base>` exists
    (``marker`` = "ma@" or "")."""
    out = set()
    for n in names:
        body = n[len(marker):]
        if "_" in body:
            rest = body.split("_", 1)[1]
            if rest and (marker + rest) in names:
                continue
        out.add(n)
    return out


def select_sources(idx, main_boxes: list) -> tuple[list, list]:
    """(ma@ locations, main-bound locations to read) for the island."""
    from gta5.assets import _priority
    ma: dict[str, tuple] = {}
    for h, ls in idx.files.get("ybn", {}).items():
        n = (idx.names.get(h) or "").lower()
        if not n.startswith("ma@") or n[3:].startswith(SKIP_PREFIXES):
            continue
        ls = [l for l in ls if "/levels/gta5" in l[0].lower() or l[0].lower().startswith("x64")]
        if ls:
            ma[n] = tuple(sorted(ls, key=lambda l: (_priority(l[0]), l[0]))[0])
    keep_ma = dedupe_names(set(ma), "ma@")
    main = {Path(loc[1]).stem.lower(): tuple(loc) for loc, _mn, _mx in main_boxes}
    keep_main = [main[n] for n in dedupe_names(set(main)) if ("ma@" + n) not in ma and not n.startswith(SKIP_PREFIXES)]
    return [ma[n] for n in sorted(keep_ma)], sorted(keep_main)


_AC = None
_TAGS: set[int] | None = None


def _init(tags: list[int]) -> None:
    global _TAGS
    _TAGS = set(tags)


def _read(loc) -> tuple | None:
    """Worker: the plant-tagged triangles of one bound."""
    global _AC
    from gta5.assets import ArchiveCache
    from gta5.ybn import parse_ybn_surfaces
    if _AC is None:
        _AC = ArchiveCache()
    try:
        r = _AC.read(tuple(loc))
        s = parse_ybn_surfaces(bytes(r.system if hasattr(r, "system") else r))
    except Exception:  # noqa: BLE001
        return None
    m = np.isin(s.proc, np.fromiter(_TAGS, np.int64)) if _TAGS else s.proc > 0
    if not m.any():
        return None
    return s.tris[m], s.proc[m], s.has_ground[m], s.ground[m]


def gather(info, ma_locs: list, main_locs: list, jobs: int, near=None, log=print) -> dict[tuple[int, int], TileData]:
    tags = [i for i in range(len(info.tags)) if info.plants_for(i) or info.objs_for(i)]
    tiles: dict[tuple[int, int], TileData] = {}
    n_ma = n_main = 0
    locs = [(l, True) for l in ma_locs] + [(l, False) for l in main_locs]
    with ProcessPoolExecutor(max_workers=jobs, initializer=_init, initargs=(tags,)) as ex:
        for (loc, is_ma), r in zip(locs, ex.map(_read, [l for l, _ in locs], chunksize=16)):
            if r is None:
                continue
            tris, proc, has, ground = r
            c = tris.astype(np.float64).mean(1)
            if near is not None:
                m = np.hypot(c[:, 0] - near[0], c[:, 1] - near[1]) <= near[2]
                if not m.any():
                    continue
                tris, proc, has, ground, c = tris[m], proc[m], has[m], ground[m], c[m]
            if is_ma:
                n_ma += len(tris)
            else:
                n_main += len(tris)
            kx = np.floor(c[:, 0] / TILE).astype(np.int64)
            ky = np.floor(c[:, 1] / TILE).astype(np.int64)
            for key in set(zip(kx.tolist(), ky.tolist())):
                m = (kx == key[0]) & (ky == key[1])
                t = tiles.setdefault(key, TileData())
                t.tris.append(tris[m])
                t.proc.append(proc[m])
                t.has.append(has[m])
                t.ground.append(ground[m])
    log(f"procedural plants: {n_ma} triangles from {len(ma_locs)} ma@ bounds, {n_main} from the main bounds "
        f"({len(main_locs)} read), {len(tiles)} tiles")
    return tiles


def write_tile(path: Path, t: TileData) -> int:
    tris = np.concatenate(t.tris).astype("<f4")
    n = len(tris)
    data = b"".join([MAGIC, struct.pack("<I", n), tris.tobytes(), np.concatenate(t.proc).astype(np.uint8).tobytes(),
                     np.concatenate(t.has).astype(np.uint8).tobytes(), np.concatenate(t.ground).astype(np.uint8).tobytes()])
    path.write_bytes(data)
    return len(data)


def read_tile(path: Path) -> TileData:
    """Inverse of write_tile (tests, tools): one TileData with single arrays."""
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError(f"{path}: not a procedural plants tile")
    n = struct.unpack_from("<I", data, 4)[0]
    o = 8
    tris = np.frombuffer(data, "<f4", n * 9, o).reshape(n, 3, 3)
    o += n * 36
    proc = np.frombuffer(data, np.uint8, n, o)
    o += n
    has = np.frombuffer(data, np.uint8, n, o).astype(bool)
    o += n
    ground = np.frombuffer(data, np.uint8, n * 12, o).reshape(n, 3, 4)
    return TileData([tris], [proc], [has], [ground])


def plant_json(p) -> dict:
    return {"tag": p.tag, "model": p.model_id, "texture": p.texture_id,
            "color": [(p.color >> 16) & 0xFF, (p.color >> 8) & 0xFF, p.color & 0xFF],
            "ground": [(p.ground_color >> 16) & 0xFF, (p.ground_color >> 8) & 0xFF, p.ground_color & 0xFF],
            "scale_xy": p.scale_xy, "scale_z": p.scale_z, "var_xy": p.var_xy, "var_z": p.var_z,
            "range_xyz": p.range_xyz, "range_z": p.range_z, "density": p.density, "density_range": p.density_range,
            "flags": p.flags, "intensity": p.intensity, "intensity_var": p.intensity_var,
            "wind_bend": p.wind_bend, "wind_var": p.wind_var, "micro": [p.micro_h, p.micro_v, p.micro_freq_h, p.micro_freq_v]}


def export_models(ac, info, out: Path, used: set[int], log=print) -> dict:
    """plantsmgr.ydd's grass<nn> (high LOD) -> models.bin; their txgrass<nn>
    textures -> tex/*.png."""
    from gta5.drawable import parse_ydd
    from gta5.procplants import model_name, texture_name
    from gta5.ytd import parse_ytd
    dd = None
    for loc in PLANTS_YDD:
        try:
            dd = parse_ydd(ac.read(loc))
            break
        except FileNotFoundError:
            continue
    if dd is None:
        raise FileNotFoundError("plantsmgr.ydd")
    models = sorted({info.plants[i].model_id for i in used})
    parts = [b"QPM1", b""]
    count = 0
    alpha = {}
    for mid in models:
        d = dd.get(model_name(mid))
        if d is None:
            log(f"  no drawable {model_name(mid)}")
            continue
        pos, nrm, uv, idx = [], [], [], []
        base = 0
        at = 0.5
        for g in d.geometries("high"):
            p = g.positions.astype(np.float32)
            n = g.attribute("normal")
            t = g.attribute("texcoord0")
            pos.append(p)
            nrm.append((n[:, :3] if n is not None else np.tile([0, 0, 1], (len(p), 1))).astype(np.float32))
            uv.append((t[:, :2] if t is not None else np.zeros((len(p), 2))).astype(np.float32))
            idx.append(g.indices.astype(np.int64) + base)
            base += len(p)
            sp = d.shaders[g.shader_index].param("AlphaTest")
            if sp is not None and sp.values is not None and float(sp.values.ravel()[0]) > 0:
                at = float(sp.values.ravel()[0])
        if not pos:
            continue
        P, N, U, I = np.concatenate(pos), np.concatenate(nrm), np.concatenate(uv), np.concatenate(idx)
        if base > 65535:
            log(f"  {model_name(mid)}: {base} vertices, skipped")
            continue
        ib = I.astype("<u2").tobytes()
        ib += b"\0" * (-len(ib) % 4)
        parts.append(struct.pack("<If2I", mid, at, len(P), len(I)) + P.astype("<f4").tobytes() + N.astype("<f4").tobytes()
                     + U.astype("<f4").tobytes() + ib)
        alpha[mid] = at
        count += 1
    parts[1] = struct.pack("<I", count)
    (out / "models.bin").write_bytes(b"".join(parts))
    td = parse_ytd(ac.read(PLANTS_YTD))
    (out / "tex").mkdir(parents=True, exist_ok=True)
    texs = sorted({info.plants[i].texture_id for i in used})
    nt = 0
    for tid in texs:
        t = td.get(texture_name(tid))
        if t is None:
            log(f"  no texture {texture_name(tid)}")
            continue
        t.save_png(out / "tex" / f"{texture_name(tid)}.png")
        nt += 1
    log(f"  {count} models, {nt} textures (alpha test {sorted(set(alpha.values()))})")
    return {"models": models, "textures": texs}


def obj_json(o) -> dict:
    return {"tag": o.tag, "model": o.model.lower(), "spacing": o.spacing, "rot_min": list(o.rot_min),
            "rot_max": list(o.rot_max), "scale": [o.scale_min, o.scale_max], "scale_z": [o.scale_z_min, o.scale_z_max],
            "z": [o.z_min, o.z_max], "dist": [o.dist_min, o.dist_max], "tint": [o.tint_min, o.tint_max],
            "flags": o.flags}


def export_objects(info, out: Path, used: set[int], log=print) -> list[str]:
    """The procedural object models used -> objs/<name>.glb (+ .json), their
    textures -> objs/tex/<key>.dds (build_scene's map export, not the shared
    gamedata/models)."""
    import build_scene as bs
    from gta5.hashes import joaat
    names = sorted({info.objs[i].model.lower() for i in used})
    if not names:
        return []
    d = out / "objs"
    (d / "tex").mkdir(parents=True, exist_ok=True)
    (d / ".gdignore").write_text("")
    bs.MODEL_DIR = d
    bs.TEX_DIR = d / "tex"
    bs._worker_init()
    ok = []
    for n in names:
        r = bs.export_one(joaat(n))
        if "error" in r:
            log(f"  object {n}: {r['error']}")
            continue
        ok.append(n)
    log(f"  {len(ok)} of {len(names)} procedural object models")
    return ok


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "gamedata" / "quest_procplants")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--near", type=float, nargs=3, metavar=("X", "Y", "R"), help="only triangles within R m of X, Y (previews)")
    a = ap.parse_args()
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.paths import cache_dir
    from gta5.procplants import parse_procedural_meta

    t0 = time.time()
    ac = ArchiveCache()
    meta = None
    for loc in PROC_META:
        try:
            r = ac.read(loc)
            meta = bytes(r.system if hasattr(r, "system") else r)
            break
        except FileNotFoundError:
            continue
    if meta is None:
        raise FileNotFoundError("procedural.meta")
    info = parse_procedural_meta(meta)
    idx = AssetIndex.load_or_build()
    bp = cache_dir() / "gta5_ybn_boxes_v2.json"
    if bp.is_file():
        boxes = json.loads(bp.read_text())
    else:
        import build_quest_pack as bqp
        boxes = bqp.ybn_boxes(a.jobs)
    ma_locs, main_locs = select_sources(idx, boxes)
    tiles = gather(info, ma_locs, main_locs, a.jobs, near=a.near)
    out: Path = a.out
    (out / "t").mkdir(parents=True, exist_ok=True)
    (out / ".gdignore").write_text("")
    for f in (out / "t").glob("*.bin"):
        f.unlink()
    total = ntri = 0
    used: set[int] = set()
    used_objs: set[int] = set()
    for (tx, ty), t in tiles.items():
        total += write_tile(out / "t" / f"{tx}_{ty}.bin", t)
        n = sum(len(x) for x in t.tris)
        ntri += n
        for pr in np.unique(np.concatenate(t.proc)):
            used.update(info.plants_for(int(pr)))
            used_objs.update(info.objs_for(int(pr)))
    mt = export_models(ac, info, out, used)
    obj_models = export_objects(info, out, used_objs)
    idx_json = {"version": 2, "tile": TILE, "space": "GTA axes", "tiles": sorted(f"{tx}_{ty}" for tx, ty in tiles),
                "triangles": ntri, "bytes": total, "plants": [plant_json(p) for p in info.plants],
                "tags": [[n, info.plants_for(i), info.objs_for(i)] for i, (n, _pt, _ot) in enumerate(info.tags)],
                "models": mt["models"], "textures": mt["textures"],
                "objects": [obj_json(o) for o in info.objs], "object_models": obj_models}
    (out / "index.json").write_text(json.dumps(idx_json, indent=1))
    print(f"wrote {len(tiles)} tiles, {ntri} triangles, {total / 1e6:.1f} MB to {out} in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
