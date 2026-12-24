"""Grass layer for the Quest world: the map's grass instance batches
(`CMapData.instancedData.GrassInstanceList`, the `*_grass_*` ymaps) and the
placements of its `grass_fur*` lawns, written per 256 m tile for
scripts/world/quest_grass.gd. The Quest pack draws neither the batches nor
the fur layers (only the lawns' base surface): every lawn read as a flat
texture (round-4 critic, Vespucci and Forum Drive).

    _tools\\py\\Scripts\\python.exe converter\\build_quest_grass.py [--out DIR]

Source: the active story-mode ymaps (the same selection as
build_quest_cables.gather). Batches keep the game's own instance records
(position quantised in the batch AABB, normal, ground colour, scale, AO;
FORMATS.md "Grass") and their batch values (lodDist, LodFadeStartDist,
LodInstFadeRange, OrientToTerrain, ScaleRange). Fur placements are the
entities whose archetype has a `grass_fur*` surface (the exported model's
json lists its shaders), with their lodDist and Godot transform; the runtime
reads the drawable from gamedata/models/map/<name>.glb.

Output (DIR, default gamedata/quest_grass): index.json (tile size, tiles,
archetype names, counts) and <tx>_<ty>.bin per tile (GTA metres / TILE),
little-endian:
    "QGR1", u32 fur placements, u32 batches
    per fur placement: u32 name index, f32 lodDist, 12 x f32 Godot transform
                       (basis columns x, y, z, origin)
    per batch: u32 name index, f32 lodDist, f32 fade start, f32 fade range,
               f32 orient to terrain, 3 x f32 scale range,
               3 x f32 AABB min, 3 x f32 AABB max (GTA axes), u32 instances,
               instances x 13 bytes: u16 x3 position (q / 65536 of the AABB),
               u8 normal x, u8 normal y (b / 255 x 2 - 1), u8 x3 colour (RGB),
               u8 scale (0..255 into the scale range), u8 AO
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

TILE = 256.0
MAGIC = b"QGR1"
YANKTON_PREFIXES = ("prologue", "des_protree_start")
INSTANCE_DTYPE = np.dtype([("pos", "<u2", (3,)), ("nx", "u1"), ("ny", "u1"), ("col", "u1", (3,)),
                           ("scale", "u1"), ("ao", "u1")])
INSTANCE_SIZE = 13
assert INSTANCE_DTYPE.itemsize == INSTANCE_SIZE


@dataclass
class FurPlacement:
    name: int                      # index into the archetype names
    lod_dist: float
    xform: list[float]             # Godot transform, 12 floats


@dataclass
class Batch:
    name: int
    lod_dist: float
    fade_start: float
    fade_range: float
    orient: float
    scale_range: tuple[float, float, float]
    aabb_min: tuple[float, float, float]
    aabb_max: tuple[float, float, float]
    inst: np.ndarray               # INSTANCE_DTYPE records


@dataclass
class Tile:
    fur: list[FurPlacement] = field(default_factory=list)
    batches: list[Batch] = field(default_factory=list)


@dataclass
class Stats:
    fur: int = 0
    batches: int = 0
    instances: int = 0
    missing_models: int = 0
    names: list[str] = field(default_factory=list)
    name_index: dict[str, int] = field(default_factory=dict)
    max_lod: float = 0.0

    def name(self, n: str) -> int:
        if n not in self.name_index:
            self.name_index[n] = len(self.names)
            self.names.append(n)
        return self.name_index[n]


def quantise(b) -> np.ndarray:
    """A parsed gta5.ymap.GrassBatch -> its instance records (INSTANCE_DTYPE),
    the game's own quantisation: position in the batch AABB as u16 / 65536,
    normal x / y bytes, RGB, raw scale byte, AO."""
    n = b.count
    out = np.zeros(n, INSTANCE_DTYPE)
    if n == 0:
        return out
    mn = np.asarray(b.aabb_min, np.float64)
    ext = np.asarray(b.aabb_max, np.float64) - mn
    ext[ext == 0] = 1.0
    q = np.floor((b.positions.astype(np.float64) - mn) / ext * 65536.0 + 0.5)
    out["pos"] = np.clip(q, 0, 65535).astype(np.uint16)
    out["nx"] = np.clip(np.floor((b.normals[:, 0] + 1.0) * 0.5 * 255.0 + 0.5), 0, 255).astype(np.uint8)
    out["ny"] = np.clip(np.floor((b.normals[:, 1] + 1.0) * 0.5 * 255.0 + 0.5), 0, 255).astype(np.uint8)
    out["col"] = b.colors.astype(np.uint8)
    out["scale"] = b.scale_raw.astype(np.uint8)
    out["ao"] = b.ao.astype(np.uint8)
    return out


def decode(inst: np.ndarray, aabb_min, aabb_max) -> np.ndarray:
    """Instance records -> GTA world positions (n, 3) (tests, tools)."""
    mn = np.asarray(aabb_min, np.float32)
    mx = np.asarray(aabb_max, np.float32)
    return mn + (mx - mn) * (inst["pos"].astype(np.float32) / 65536.0)


def has_shader(model_dir: Path, name: str, prefix: str, cache: dict[str, bool]) -> bool:
    if name not in cache:
        p = model_dir / f"{name}.json"
        ok = False
        if p.is_file():
            try:
                ok = any(str(s).startswith(prefix) for s in json.loads(p.read_text()).get("shaders", []))
            except (OSError, ValueError):
                ok = False
        cache[name] = ok
    return cache[name]


def gather(ms, model_dir: Path, st: Stats, log=print) -> dict[tuple[int, int], Tile]:
    import build_scene as bs
    from gta5.ymap import parse_ymap

    act = [i for i in ms.active
           if not ((ms.ymaps[i]["flags"] & 1) and ms.ymaps[i]["name"] not in bs.STORY_IPLS)
           and not ms.ymaps[i]["name"].startswith(YANKTON_PREFIXES)]
    tiles: dict[tuple[int, int], Tile] = {}
    fur_cache: dict[str, bool] = {}
    model_ok: dict[str, bool] = {}
    for yi in act:
        y = ms.ymaps[yi]
        # fur lawns: placed entities
        if y["n_entities"]:
            ents = ms.entities(yi)
            for k in range(len(ents)):
                e = ents[k]
                if int(e["mlo"]) != 0:
                    continue
                h = int(e["archetype"])
                nm = bs.arch_name(h, ms.idx)
                if not has_shader(model_dir, nm, "grass_fur", fur_cache):
                    continue
                fl = int(e["flags"])
                if fl & bs.ONLY_REFLECTIONS or fl & bs.FLAG_ONLY_RENDER_IN_SHADOWS:
                    continue
                ld = float(e["lod_dist"])
                if ld <= 0:
                    a = ms.idx.archetypes.get(h)
                    ld = float(a["lod_dist"]) if a else 100.0
                key = (math.floor(float(e["pos"][0]) / TILE), math.floor(float(e["pos"][1]) / TILE))
                tiles.setdefault(key, Tile()).fur.append(FurPlacement(st.name(nm), ld, bs.godot_transform(e)))
                st.fur += 1
                st.max_lod = max(st.max_lod, ld)
        # grass batches
        if not y.get("grass"):
            continue
        parsed = parse_ymap(ms.ac.read(tuple(y["loc"])))
        for b in parsed.grass_batches:
            if b.count == 0:
                continue
            nm = bs.arch_name(int(b.archetype), ms.idx)
            if nm not in model_ok:
                model_ok[nm] = (model_dir / f"{nm}.glb").is_file()
                if not model_ok[nm]:
                    st.missing_models += 1
            if not model_ok[nm]:
                continue
            c = (np.asarray(b.aabb_min) + np.asarray(b.aabb_max)) * 0.5
            key = (math.floor(float(c[0]) / TILE), math.floor(float(c[1]) / TILE))
            ld = float(max(b.lod_dist, 1))
            tiles.setdefault(key, Tile()).batches.append(Batch(
                st.name(nm), ld, float(b.lod_fade_start_dist), float(b.lod_inst_fade_range),
                float(b.orient_to_terrain), tuple(float(x) for x in b.scale_range),
                tuple(float(x) for x in b.aabb_min), tuple(float(x) for x in b.aabb_max), quantise(b)))
            st.batches += 1
            st.instances += b.count
            st.max_lod = max(st.max_lod, ld)
    log(f"grass: {st.fur} fur placements, {st.batches} batches, {st.instances} instances of "
        f"{len(st.names)} archetypes in {len(tiles)} tiles ({st.missing_models} batch archetypes without a model)")
    return tiles


def write_tile(path: Path, t: Tile) -> int:
    parts = [MAGIC, struct.pack("<2I", len(t.fur), len(t.batches))]
    for f in t.fur:
        parts.append(struct.pack("<If12f", f.name, f.lod_dist, *f.xform))
    for b in t.batches:
        parts.append(struct.pack("<I4f3f3f3fI", b.name, b.lod_dist, b.fade_start, b.fade_range, b.orient,
                                 *b.scale_range, *b.aabb_min, *b.aabb_max, len(b.inst)))
        parts.append(np.ascontiguousarray(b.inst, INSTANCE_DTYPE).tobytes())
    data = b"".join(parts)
    path.write_bytes(data)
    return len(data)


def read_tile(path: Path) -> Tile:
    """Inverse of write_tile (tests, tools)."""
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError(f"{path}: not a grass tile")
    nf, nb = struct.unpack_from("<2I", data, 4)
    off = 12
    t = Tile()
    for _ in range(nf):
        v = struct.unpack_from("<If12f", data, off)
        off += 56
        t.fur.append(FurPlacement(v[0], v[1], list(v[2:])))
    for _ in range(nb):
        v = struct.unpack_from("<I4f3f3f3fI", data, off)
        off += 60
        n = v[-1]
        inst = np.frombuffer(data, INSTANCE_DTYPE, n, off).copy()
        off += n * INSTANCE_SIZE
        t.batches.append(Batch(v[0], v[1], v[2], v[3], v[4], tuple(v[5:8]), tuple(v[8:11]), tuple(v[11:14]), inst))
    return t


def write_all(tiles: dict[tuple[int, int], Tile], out: Path, st: Stats) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    for f in out.glob("*.bin"):
        f.unlink()
    total = 0
    for (tx, ty), t in tiles.items():
        total += write_tile(out / f"{tx}_{ty}.bin", t)
    idx = {"version": 1, "tile": TILE, "space": "gta tiles; fur transforms in Godot axes, batch AABBs in GTA axes",
           "tiles": sorted(f"{tx}_{ty}" for tx, ty in tiles), "names": st.names, "fur": st.fur,
           "batches": st.batches, "instances": st.instances, "max_lod_dist": st.max_lod, "bytes": total}
    (out / "index.json").write_text(json.dumps(idx, indent=1))
    return idx


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "gamedata" / "quest_grass")
    ap.add_argument("--models", type=Path, default=REPO_ROOT / "gamedata" / "models" / "map")
    a = ap.parse_args()
    import build_scene as bs

    t0 = time.time()
    ms = bs.MapState()
    st = Stats()
    tiles = gather(ms, a.models, st)
    idx = write_all(tiles, a.out, st)
    print(f"wrote {len(idx['tiles'])} tiles, {idx['bytes'] / 1e6:.1f} MB, max lodDist {idx['max_lod_dist']:.0f} m "
          f"to {a.out} in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
