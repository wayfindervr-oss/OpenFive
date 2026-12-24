"""Surface material grid for footsteps, tyres and impacts: the game's static map collision
(YBN) -> the material type (materials.dat row) of the topmost upward-facing collision
triangle per 1 m cell, with its height.

Output (gitignored, part of the audio pack): ``gamedata/audio/surfaces/<tx>_<ty>.bin`` per
128 m tile that has collision: ``u32 n, zlib(u8 material[128 * 128]) (n bytes; row + 1,
0 = none), zlib(i16 height steps[128 * 128])`` with the height in 0.5 m units stored as the
difference to the previous cell of its row (first cell: to 0; no surface: -32768 absolute,
the next cell restarts from 0), rows y-major, cell (i, j) = GTA x0 + i, y0 + j, tile origin
(tx * 128, ty * 128); plus ``surfaces/index.json``. The runtime
(scripts/audio/surfaces.gd) answers "what is under this point": the topmost surface at or
below the point + 0.5 m when the stored one is the topmost (one layer: under a bridge or
an overhang the deck's material is read, documented).

    python -m gta5.audio_surfaces [--jobs 12] [--box x0,y0,x1,y1]
"""

from __future__ import annotations

import json
import os
import struct
import sys
import time
import zlib
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

TILE = 128
NOZ = -32768

try:
    from numba import njit
except Exception:  # pragma: no cover
    def njit(*a, **k):  # type: ignore[no-redef]
        return a[0] if a and callable(a[0]) else (lambda f: f)


@njit
def _raster(tris, mats, x0, y0, w, h, mat_out, z_out):
    """Topmost upward-facing triangle per 1 m cell centre of a w x h grid at (x0, y0)."""
    for k in range(tris.shape[0]):
        ax, ay, az = tris[k, 0, 0], tris[k, 0, 1], tris[k, 0, 2]
        bx, by, bz = tris[k, 1, 0], tris[k, 1, 1], tris[k, 1, 2]
        cx, cy, cz = tris[k, 2, 0], tris[k, 2, 1], tris[k, 2, 2]
        ux, uy, uz = bx - ax, by - ay, bz - az
        vx, vy, vz = cx - ax, cy - ay, cz - az
        nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
        ln = (nx * nx + ny * ny + nz * nz) ** 0.5
        if ln <= 0.0:
            continue
        if abs(nz) / ln < 0.35:      # walls and steep faces carry no footsteps
            continue
        d = ux * vy - uy * vx
        if d == 0.0:
            continue
        i0 = int(np.floor(min(ax, bx, cx) - x0 - 0.5)) + 1
        i1 = int(np.floor(max(ax, bx, cx) - x0 - 0.5))
        j0 = int(np.floor(min(ay, by, cy) - y0 - 0.5)) + 1
        j1 = int(np.floor(max(ay, by, cy) - y0 - 0.5))
        if i1 < 0 or j1 < 0 or i0 >= w or j0 >= h:
            continue
        i0 = max(i0, 0)
        j0 = max(j0, 0)
        i1 = min(i1, w - 1)
        j1 = min(j1, h - 1)
        for j in range(j0, j1 + 1):
            py = y0 + j + 0.5 - ay
            for i in range(i0, i1 + 1):
                px = x0 + i + 0.5 - ax
                s = (px * vy - py * vx) / d
                t = (ux * py - uy * px) / d
                if s < -1e-6 or t < -1e-6 or s + t > 1.0 + 1e-6:
                    continue
                z = az + s * uz + t * vz
                zd = int(round(z * 10.0))
                if zd > z_out[j, i]:
                    z_out[j, i] = zd
                    mat_out[j, i] = mats[k] + 1


def _work(job):
    from .assets import ArchiveCache
    from .ybn import parse_ybn_surfaces
    global _AC
    try:
        _AC  # noqa: B018
    except NameError:
        _AC = ArchiveCache()  # noqa: F841
    loc = job
    try:
        r = _AC.read(tuple(loc))
        sf = parse_ybn_surfaces(r.system if hasattr(r, "system") else r)
    except Exception:  # noqa: BLE001
        return {}
    if len(sf.tris) == 0:
        return {}
    t = sf.tris.astype(np.float64)
    mn, mx = t.min(axis=(0, 1)), t.max(axis=(0, 1))
    out = {}
    for tx in range(int(np.floor(mn[0] / TILE)), int(np.floor(mx[0] / TILE)) + 1):
        for ty in range(int(np.floor(mn[1] / TILE)), int(np.floor(mx[1] / TILE)) + 1):
            x0, y0 = tx * TILE, ty * TILE
            sel = (t[:, :, 0].max(1) >= x0) & (t[:, :, 0].min(1) <= x0 + TILE) & (t[:, :, 1].max(1) >= y0) & (t[:, :, 1].min(1) <= y0 + TILE)
            if not sel.any():
                continue
            m = np.zeros((TILE, TILE), np.uint8)
            z = np.full((TILE, TILE), NOZ, np.int32)
            _raster(t[sel], sf.mtype[sel].astype(np.int32), float(x0), float(y0), TILE, TILE, m, z)
            if (m > 0).any():
                out[(tx, ty)] = (m, z)
    return out


def encode_tile(m: np.ndarray, z: np.ndarray) -> bytes:
    zq = np.where(z == NOZ, 0, np.floor((z.astype(np.int64) + 2) / 5)).astype(np.int64)   # decimetres -> 0.5 m
    d = np.diff(np.concatenate([np.zeros((TILE, 1), np.int64), zq], 1), axis=1)
    d = np.where(z == NOZ, NOZ, d)
    # a cell after a "no surface" cell restarts from 0
    after = np.concatenate([np.zeros((TILE, 1), bool), z[:, :-1] == NOZ], 1)
    d = np.where(after & (z != NOZ), zq, d)
    cm = zlib.compress(m.astype(np.uint8).tobytes(), 9)
    cz = zlib.compress(np.clip(d, -32768, 32767).astype("<i2").tobytes(), 9)
    return struct.pack("<I", len(cm)) + cm + cz


def decode_tile(data: bytes) -> tuple[np.ndarray, np.ndarray]:
    n = struct.unpack_from("<I", data, 0)[0]
    m = np.frombuffer(zlib.decompress(data[4:4 + n]), np.uint8).reshape(TILE, TILE)
    d = np.frombuffer(zlib.decompress(data[4 + n:]), "<i2").reshape(TILE, TILE).astype(np.int64)
    z = np.zeros((TILE, TILE), np.float64)
    for j in range(TILE):
        acc = 0
        for i in range(TILE):
            if d[j, i] == NOZ:
                z[j, i] = np.nan
                acc = 0
                continue
            acc += d[j, i]
            z[j, i] = acc * 0.5
    return m, z


def export_surfaces(jobs: int = 12, box: tuple[float, float, float, float] | None = None, log=print) -> dict:
    from multiprocessing import Pool

    from .audio_export import gamedata_audio
    from .paths import cache_dir
    boxes = json.loads((cache_dir() / "gta5_ybn_boxes_v2.json").read_text())
    locs = []
    for loc, mn, mx in boxes:
        if box and (mx[0] < box[0] or mn[0] > box[2] or mx[1] < box[1] or mn[1] > box[3]):
            continue
        locs.append(loc)
    log(f"surfaces: {len(locs)} YBNs")
    tiles: dict = {}
    t0 = time.time()
    with Pool(jobs) as pool:
        for n, part in enumerate(pool.imap_unordered(_work, locs, chunksize=8)):
            for k, (m, z) in part.items():
                if k not in tiles:
                    tiles[k] = (m, z)
                    continue
                M, Z = tiles[k]
                up = z > Z
                M[up] = m[up]
                Z[up] = z[up]
            if n % 500 == 0:
                log(f"  {n}/{len(locs)} YBNs, {len(tiles)} tiles, {time.time() - t0:.0f} s")
    out = gamedata_audio() / "surfaces"
    out.mkdir(parents=True, exist_ok=True)
    total = 0
    for (tx, ty), (m, z) in tiles.items():
        data = encode_tile(m, z)
        (out / f"{tx}_{ty}.bin").write_bytes(data)
        total += len(data)
    (out / "index.json").write_text(json.dumps({"tile": TILE, "cell": 1, "tiles": sorted(f"{a}_{b}" for a, b in tiles)}))
    stats = {"tiles": len(tiles), "bytes": total, "seconds": round(time.time() - t0)}
    log(f"surfaces: {stats}")
    return stats


def material_at(x: float, y: float, z: float | None = None) -> int:
    """Reader (tests / tools): materials.dat row under (x, y), -1 for none."""
    from .audio_export import gamedata_audio
    tx, ty = int(np.floor(x / TILE)), int(np.floor(y / TILE))
    p = gamedata_audio() / "surfaces" / f"{tx}_{ty}.bin"
    if not p.is_file():
        return -1
    m, zz = decode_tile(p.read_bytes())
    i, j = int(np.floor(x - tx * TILE)), int(np.floor(y - ty * TILE))
    if z is not None and not np.isnan(zz[j, i]) and zz[j, i] > z + 1.0:
        return -1
    return int(m[j, i]) - 1


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 4) - 4))
    ap.add_argument("--box", default="")
    a = ap.parse_args()
    box = tuple(float(v) for v in a.box.split(",")) if a.box else None
    export_surfaces(a.jobs, box)  # type: ignore[arg-type]


if __name__ == "__main__":
    _main()
